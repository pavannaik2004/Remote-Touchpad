import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// Raw bytes per `file_chunk` (43 692 base64 characters, so a chunk frame
/// stays near 44 KB, under the server's 64 KB `max_size`).
const fileChunkSize = 32768;

/// The PC refuses anything bigger (`file_error too_large`).
const fileMaxSize = 2147483648;

enum TransferState { queued, sending, finishing, saved, failed, cancelled }

/// A file picked to send. [open] is called once, when its turn comes.
class OutgoingFile {
  const OutgoingFile({
    required this.name,
    required this.size,
    required this.open,
  });

  final String name;
  final int size;
  final Stream<List<int>> Function() open;
}

/// One file in the send queue. Changed only by [FileSender].
class FileTransfer {
  FileTransfer._(this.id, this._source);

  final String id;
  final OutgoingFile _source;
  int _acked = 0;
  TransferState _state = TransferState.queued;
  String? _error;
  String? _savedName;

  String get name => _source.name;
  int get size => _source.size;

  /// Bytes the PC has confirmed writing.
  int get ackedBytes => _acked;
  TransferState get state => _state;

  /// Why it failed, in words for the user.
  String? get error => _error;

  /// The name the PC saved it under (may differ: `photo (1).jpg`).
  String? get savedName => _savedName;

  bool get isFinished =>
      _state == TransferState.saved ||
      _state == TransferState.failed ||
      _state == TransferState.cancelled;

  double get progress {
    if (size == 0) return _state == TransferState.saved ? 1 : 0;
    return _acked / size;
  }
}

/// The phone side of the Send-file tab: a queue that streams one file at a
/// time to the PC.
///
/// ```
/// C→S file_start{id,name,size}  file_chunk{id,seq,data}  file_end{id}
///     file_cancel{id}
/// S→C file_ack{id,seq}  file_saved{id,name,path}  file_error{id,reason}
/// ```
///
/// At most [window] chunks are unacked; the PC acks a chunk once it is on
/// disk, and the source stream is paused while the window is full, so only a
/// few chunks are ever in memory. Owned by `HomeShell`, not the tab body: a
/// transfer must survive a tab switch and the picker hiding the app.
///
/// No resume: a dropped connection fails the active file (the PC deletes its
/// partial) and the queue carries on after the reconnect.
class FileSender extends ChangeNotifier {
  FileSender({
    required void Function(Map<String, dynamic> packet) send,
    required Stream<Map<String, dynamic>> messages,
    required Stream<bool> connection,
    required bool connected,
    this.ackTimeout = const Duration(seconds: 15),
    this.window = 4,
    this.chunkSize = fileChunkSize,
    String Function()? newId,
  })  : _send = send,
        _connected = connected,
        _newId = newId ?? _randomId {
    _msgSub = messages.listen(_onMessage);
    _connSub = connection.listen(_onConnection);
  }

  final void Function(Map<String, dynamic>) _send;
  final String Function() _newId;
  final Duration ackTimeout;
  final int window;
  final int chunkSize;

  final _transfers = <FileTransfer>[];
  late final StreamSubscription<Map<String, dynamic>> _msgSub;
  late final StreamSubscription<bool> _connSub;
  bool _connected;
  bool _disposed = false;

  // The active transfer.
  FileTransfer? _active;
  StreamSubscription<List<int>>? _source;
  final _buffer = BytesBuilder(copy: false);
  final _inFlight = Queue<int>(); // byte length of each unacked chunk
  int _nextSeq = 0;
  int _ackSeq = 0;
  int _read = 0;
  bool _sourceDone = false;
  Timer? _timer;

  List<FileTransfer> get transfers => List.unmodifiable(_transfers);

  /// Nothing queued, sending or waiting for the PC.
  bool get idle => _transfers.every((t) => t.isFinished);

  void enqueue(List<OutgoingFile> files) {
    for (final f in files) {
      final t = FileTransfer._(_newId(), f);
      if (f.size < 0 || f.size > fileMaxSize) {
        t._state = TransferState.failed;
        t._error = 'Too big (max 2 GB)';
      }
      _transfers.add(t);
    }
    _changed();
    _pump();
  }

  void cancel(String id) {
    final t = _find(id);
    if (t == null || t.isFinished) return;
    if (identical(t, _active)) {
      _send({'type': 'file_cancel', 'id': id});
      _endActive(TransferState.cancelled);
      _pump();
    } else {
      t._state = TransferState.cancelled;
      _changed();
    }
  }

  void clearFinished() {
    _transfers.removeWhere((t) => t.isFinished);
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    final a = _active;
    if (a != null) {
      _send({'type': 'file_cancel', 'id': a.id});
      _endActive(TransferState.cancelled);
    }
    _msgSub.cancel();
    _connSub.cancel();
    super.dispose();
  }

  // ── Queue ───────────────────────────────────────────────────────────────

  void _pump() {
    if (_disposed || _active != null || !_connected) return;
    final next = _transfers
        .where((t) => t.state == TransferState.queued)
        .firstOrNull;
    if (next == null) return;
    _active = next
      .._state = TransferState.sending
      .._acked = 0;
    _nextSeq = _ackSeq = _read = 0;
    _sourceDone = false;
    _send({
      'type': 'file_start',
      'id': next.id,
      'name': next.name,
      'size': next.size,
    });
    _changed();
    try {
      _source = next._source.open().listen(
            _onData,
            onError: (Object _) => _fail('Could not read the file'),
            onDone: _onSourceDone,
            cancelOnError: true,
          );
    } catch (_) {
      _fail('Could not read the file');
    }
  }

  void _onData(List<int> bytes) {
    final t = _active;
    if (t == null) return;
    _read += bytes.length;
    if (_read > t.size) {
      _fail('File changed while sending');
      return;
    }
    _buffer.add(bytes);
    _drain();
  }

  void _onSourceDone() {
    _source = null;
    _sourceDone = true;
    _drain();
  }

  /// Sends what the window allows, pauses or resumes the source, and sends
  /// `file_end` once everything is acked.
  void _drain() {
    final t = _active;
    if (t == null) return;
    while (_inFlight.length < window) {
      if (_buffer.length >= chunkSize) {
        _sendChunk(chunkSize);
      } else if (_sourceDone && _buffer.isNotEmpty) {
        _sendChunk(_buffer.length);
      } else {
        break;
      }
    }
    final src = _source;
    if (src != null) {
      final full = _buffer.length >= chunkSize;
      if (full && !src.isPaused) {
        src.pause();
      } else if (!full && src.isPaused) {
        src.resume();
      }
    }
    if (_sourceDone &&
        _buffer.isEmpty &&
        _inFlight.isEmpty &&
        t.state == TransferState.sending) {
      if (_read != t.size) {
        _fail('File changed while sending');
        return;
      }
      _send({'type': 'file_end', 'id': t.id});
      t._state = TransferState.finishing;
      _armTimer();
      _changed();
    }
  }

  void _sendChunk(int n) {
    final all = _buffer.takeBytes();
    final chunk = Uint8List.sublistView(all, 0, n);
    if (all.length > n) _buffer.add(Uint8List.sublistView(all, n));
    _send({
      'type': 'file_chunk',
      'id': _active!.id,
      'seq': _nextSeq++,
      'data': base64Encode(chunk),
    });
    _inFlight.add(n);
    _armTimer();
  }

  // ── PC replies and connection ──────────────────────────────────────────

  void _onMessage(Map<String, dynamic> msg) {
    final t = _active;
    if (_disposed || t == null || msg['id'] != t.id) return;
    switch (msg['type']) {
      case 'file_ack':
        if (msg['seq'] != _ackSeq || _inFlight.isEmpty) return;
        _ackSeq++;
        t._acked += _inFlight.removeFirst();
        _armTimer();
        _changed();
        _drain();
      case 'file_saved':
        if (t.state != TransferState.finishing) return;
        final name = msg['name'];
        t._savedName = name is String ? name : t.name;
        _endActive(TransferState.saved);
        _pump();
      case 'file_error':
        t._error = _reasonText(msg['reason']);
        _endActive(TransferState.failed);
        _pump();
    }
  }

  void _onConnection(bool connected) {
    if (_disposed) return;
    _connected = connected;
    if (!connected) {
      if (_active != null) {
        // The socket is gone; the PC deletes the partial when it closes.
        _active!._error = 'Connection lost';
        _endActive(TransferState.failed);
      }
    } else {
      _pump();
    }
  }

  static String _reasonText(Object? reason) => switch (reason) {
        'no_space' => 'Not enough space on the PC',
        'too_large' => 'Too big (max 2 GB)',
        'busy' => 'PC is busy, try again',
        'write_failed' => 'PC could not save the file',
        _ => 'Transfer failed, try again',
      };

  // ── Helpers ─────────────────────────────────────────────────────────────

  /// Restarts the timeout while the PC owes an ack or `file_saved`.
  void _armTimer() {
    _timer?.cancel();
    _timer = null;
    final t = _active;
    if (t == null) return;
    if (_inFlight.isNotEmpty || t.state == TransferState.finishing) {
      _timer = Timer(ackTimeout, () => _fail('PC stopped responding'));
    }
  }

  /// Fails the active transfer locally and tells the PC to drop it.
  void _fail(String message) {
    final t = _active;
    if (t == null) return;
    _send({'type': 'file_cancel', 'id': t.id});
    t._error = message;
    _endActive(TransferState.failed);
    _pump();
  }

  void _endActive(TransferState state) {
    final t = _active;
    if (t == null) return;
    t._state = state;
    _source?.cancel();
    _source = null;
    _timer?.cancel();
    _timer = null;
    _buffer.clear();
    _inFlight.clear();
    _active = null;
    _changed();
  }

  FileTransfer? _find(String id) =>
      _transfers.where((t) => t.id == id).firstOrNull;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static final _rng = Random.secure();
  static String _randomId() => List.generate(
          8, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0'))
      .join();
}

/// `812 B`, `4.0 KB`, `2.3 MB`, `1.2 GB` (1024-based), like the PC's
/// `format_size`.
String formatBytes(int n) {
  if (n < 1024) return '$n B';
  var v = n.toDouble();
  for (final unit in const ['KB', 'MB', 'GB']) {
    v /= 1024;
    if (v < 1024 || unit == 'GB') return '${v.toStringAsFixed(1)} $unit';
  }
  return '${v.toStringAsFixed(1)} GB';
}
