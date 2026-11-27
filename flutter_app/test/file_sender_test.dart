import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/file_sender.dart';

/// A file source the test feeds by hand, counting pause/resume/cancel.
class _Source {
  _Source() {
    ctrl = StreamController<List<int>>(
      onPause: () => pauses++,
      onResume: () => resumes++,
      onCancel: () => cancelled = true,
    );
  }
  late final StreamController<List<int>> ctrl;
  int pauses = 0, resumes = 0;
  bool cancelled = false;
  bool get paused => ctrl.isPaused;
}

class _Harness {
  _Harness({bool connected = true}) {
    var n = 0;
    sender = FileSender(
      send: sent.add,
      messages: messages.stream,
      connection: connection.stream,
      connected: connected,
      newId: () => 'f${++n}',
    );
  }

  final sent = <Map<String, dynamic>>[];
  final messages = StreamController<Map<String, dynamic>>.broadcast();
  final connection = StreamController<bool>.broadcast();
  late final FileSender sender;

  Iterable<Map<String, dynamic>> ofType(String t) =>
      sent.where((p) => p['type'] == t);

  int get unacked => ofType('file_chunk').length - acks;
  int acks = 0;

  void ack(FakeAsync async, String id, int seq) {
    messages.add({'type': 'file_ack', 'id': id, 'seq': seq});
    acks++;
    _acked[id] = (_acked[id] ?? 0) + 1;
    async.flushMicrotasks();
  }

  /// Acks every chunk of [id], including ones sent in reply to these acks.
  void ackAll(FakeAsync async, String id) {
    while (true) {
      final chunks = ofType('file_chunk').where((p) => p['id'] == id).toList();
      final acked = _acked[id] ?? 0;
      if (acked >= chunks.length) break;
      ack(async, id, chunks[acked]['seq'] as int);
    }
  }

  final _acked = <String, int>{};
}

OutgoingFile _file(String name, int size, _Source src) =>
    OutgoingFile(name: name, size: size, open: () => src.ctrl.stream);

OutgoingFile _bytes(String name, List<int> data) => OutgoingFile(
    name: name, size: data.length, open: () => Stream.value(data));

void main() {
  test('starts, chunks to 32 KB base64 and keeps at most 4 unacked', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('v.bin', 6 * fileChunkSize, src)]);
      async.flushMicrotasks();
      expect(h.sent.first,
          {'type': 'file_start', 'id': 'f1', 'name': 'v.bin', 'size': 6 * fileChunkSize});

      src.ctrl.add(List.filled(6 * fileChunkSize, 7));
      async.flushMicrotasks();
      final chunks = h.ofType('file_chunk').toList();
      expect(chunks.map((c) => c['seq']), [0, 1, 2, 3]);
      for (final c in chunks) {
        expect(base64Decode(c['data'] as String).length, fileChunkSize);
      }
      expect(src.paused, isTrue);
      expect(h.sender.transfers.single.state, TransferState.sending);

      h.ack(async, 'f1', 0);
      expect(h.ofType('file_chunk').last['seq'], 4);
      expect(h.unacked, 4);
      expect(h.sender.transfers.single.ackedBytes, fileChunkSize);

      src.ctrl.close();
      async.flushMicrotasks();
      h.ackAll(async, 'f1');
      expect(h.ofType('file_chunk').length, 6);
      expect(h.sent.last, {'type': 'file_end', 'id': 'f1'});
      expect(h.sender.transfers.single.state, TransferState.finishing);
      expect(h.sender.transfers.single.progress, 1.0);
    });
  });

  test('source chunks smaller than 32 KB are combined', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('v.bin', 40000, src)]);
      async.flushMicrotasks();
      for (var i = 0; i < 40; i++) {
        src.ctrl.add(List.filled(1000, i));
      }
      src.ctrl.close();
      async.flushMicrotasks();
      h.ackAll(async, 'f1');
      final sizes = h
          .ofType('file_chunk')
          .map((c) => base64Decode(c['data'] as String).length)
          .toList();
      expect(sizes, [fileChunkSize, 40000 - fileChunkSize]);
      expect(h.sent.last, {'type': 'file_end', 'id': 'f1'});
    });
  });

  test('exact multiple sends no empty chunk', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('a.bin', List.filled(2 * fileChunkSize, 1))]);
      async.flushMicrotasks();
      expect(h.ofType('file_chunk').map((c) => c['seq']), [0, 1]);
      h.ackAll(async, 'f1');
      expect(h.sent.last, {'type': 'file_end', 'id': 'f1'});
    });
  });

  test('empty file sends start then end', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('e.txt', const [])]);
      async.flushMicrotasks();
      expect(h.sent.map((p) => p['type']), ['file_start', 'file_end']);
    });
  });

  test("saved uses the PC's final name", () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('a.jpg', [1, 2, 3])]);
      async.flushMicrotasks();
      h.ackAll(async, 'f1');
      h.messages.add({
        'type': 'file_saved', 'id': 'f1', 'name': 'a (1).jpg',
        'path': r'C:\Users\x\Downloads\RemoteTouchpad\a (1).jpg'
      });
      async.flushMicrotasks();
      final t = h.sender.transfers.single;
      expect(t.state, TransferState.saved);
      expect(t.savedName, 'a (1).jpg');
      expect(t.isFinished, isTrue);
      expect(h.sender.idle, isTrue);
    });
  });

  test('file_error maps to a message', () {
    const cases = {
      'no_space': 'Not enough space on the PC',
      'too_large': 'Too big (max 2 GB)',
      'busy': 'PC is busy, try again',
      'write_failed': 'PC could not save the file',
      'bad_sequence': 'Transfer failed, try again',
      'whatever': 'Transfer failed, try again',
    };
    for (final entry in cases.entries) {
      fakeAsync((async) {
        final h = _Harness();
        h.sender.enqueue([_bytes('a.jpg', [1])]);
        async.flushMicrotasks();
        h.messages.add({'type': 'file_error', 'id': 'f1', 'reason': entry.key});
        async.flushMicrotasks();
        final t = h.sender.transfers.single;
        expect(t.state, TransferState.failed, reason: entry.key);
        expect(t.error, entry.value);
        expect(h.ofType('file_cancel'), isEmpty);
      });
    }
  });

  test('files send one at a time', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('a', [1]), _bytes('b', [2])]);
      async.flushMicrotasks();
      expect(h.ofType('file_start').map((p) => p['id']), ['f1']);
      expect(h.sender.transfers[1].state, TransferState.queued);
      h.ackAll(async, 'f1');
      expect(h.ofType('file_start').length, 1);
      h.messages.add({'type': 'file_saved', 'id': 'f1', 'name': 'a', 'path': 'p'});
      async.flushMicrotasks();
      expect(h.ofType('file_start').map((p) => p['id']), ['f1', 'f2']);
    });
  });

  test('cancel of the active file sends file_cancel and starts the next', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 100, src), _bytes('b', [2])]);
      async.flushMicrotasks();
      h.sender.cancel('f1');
      async.flushMicrotasks();
      expect(h.ofType('file_cancel').single, {'type': 'file_cancel', 'id': 'f1'});
      expect(h.sender.transfers.first.state, TransferState.cancelled);
      expect(src.cancelled, isTrue);
      expect(h.ofType('file_start').last['id'], 'f2');
    });
  });

  test('cancel of a queued file sends nothing', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 100, src), _bytes('b', [2])]);
      async.flushMicrotasks();
      h.sender.cancel('f2');
      async.flushMicrotasks();
      expect(h.ofType('file_cancel'), isEmpty);
      expect(h.sender.transfers[1].state, TransferState.cancelled);
      expect(h.sender.transfers[0].state, TransferState.sending);
    });
  });

  test('disconnect fails the active file and the queue waits for reconnect', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 100, src), _bytes('b', [2])]);
      async.flushMicrotasks();
      h.connection.add(false);
      async.flushMicrotasks();
      final a = h.sender.transfers[0];
      expect(a.state, TransferState.failed);
      expect(a.error, 'Connection lost');
      expect(src.cancelled, isTrue);
      expect(h.ofType('file_start').length, 1);
      expect(h.sender.transfers[1].state, TransferState.queued);

      h.connection.add(true);
      async.flushMicrotasks();
      expect(h.ofType('file_start').last['id'], 'f2');
    });
  });

  test('enqueue while disconnected waits', () {
    fakeAsync((async) {
      final h = _Harness(connected: false);
      h.sender.enqueue([_bytes('a', [1])]);
      async.flushMicrotasks();
      expect(h.sent, isEmpty);
      expect(h.sender.transfers.single.state, TransferState.queued);
      expect(h.sender.idle, isFalse);
      h.connection.add(true);
      async.flushMicrotasks();
      expect(h.ofType('file_start').length, 1);
    });
  });

  test('no ack for 15 s cancels with PC stopped responding', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('a', [1, 2, 3])]);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 14));
      expect(h.sender.transfers.single.state, TransferState.sending);
      async.elapse(const Duration(seconds: 2));
      expect(h.ofType('file_cancel').single['id'], 'f1');
      expect(h.sender.transfers.single.state, TransferState.failed);
      expect(h.sender.transfers.single.error, 'PC stopped responding');
    });
  });

  test('waiting for file_saved also times out', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([_bytes('a', [1])]);
      async.flushMicrotasks();
      h.ackAll(async, 'f1');
      async.elapse(const Duration(seconds: 16));
      expect(h.sender.transfers.single.error, 'PC stopped responding');
    });
  });

  test('a slow source with nothing owed never times out', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 10, src)]);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 60));
      expect(h.sender.transfers.single.state, TransferState.sending);
    });
  });

  test('source longer than size fails locally', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([
        OutgoingFile(name: 'a', size: 2, open: () => Stream.value([1, 2, 3]))
      ]);
      async.flushMicrotasks();
      final t = h.sender.transfers.single;
      expect(t.state, TransferState.failed);
      expect(t.error, 'File changed while sending');
      expect(h.ofType('file_cancel').single['id'], 'f1');
      expect(h.ofType('file_end'), isEmpty);
    });
  });

  test('source shorter than size fails locally', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([
        OutgoingFile(name: 'a', size: 5, open: () => Stream.value([1, 2]))
      ]);
      async.flushMicrotasks();
      h.ackAll(async, 'f1');
      final t = h.sender.transfers.single;
      expect(t.state, TransferState.failed);
      expect(t.error, 'File changed while sending');
      expect(h.ofType('file_cancel').single['id'], 'f1');
      expect(h.ofType('file_end'), isEmpty);
    });
  });

  test('source error fails with Could not read the file', () {
    fakeAsync((async) {
      final h = _Harness();
      h.sender.enqueue([
        OutgoingFile(
            name: 'a', size: 5, open: () => Stream.error(Exception('io')))
      ]);
      async.flushMicrotasks();
      expect(h.sender.transfers.single.error, 'Could not read the file');
      expect(h.ofType('file_cancel').single['id'], 'f1');
    });
  });

  test('over 2 GB fails at enqueue without sending', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('big', fileMaxSize + 1, src)]);
      async.flushMicrotasks();
      expect(h.sent, isEmpty);
      expect(h.sender.transfers.single.state, TransferState.failed);
      expect(h.sender.transfers.single.error, 'Too big (max 2 GB)');
    });
  });

  test('clearFinished keeps active and queued', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([
        _file('big', fileMaxSize + 1, src),
        _file('a', 100, _Source()),
        _bytes('b', [1]),
      ]);
      async.flushMicrotasks();
      h.sender.clearFinished();
      expect(h.sender.transfers.map((t) => t.name), ['a', 'b']);
    });
  });

  test('dispose cancels the active transfer', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 100, src)]);
      async.flushMicrotasks();
      h.sender.dispose();
      async.flushMicrotasks();
      expect(h.ofType('file_cancel').single['id'], 'f1');
      expect(src.cancelled, isTrue);
      h.connection.add(true);
      h.messages.add({'type': 'file_ack', 'id': 'f1', 'seq': 0});
      async.flushMicrotasks(); // no use-after-dispose
    });
  });

  test('acks for another id are ignored', () {
    fakeAsync((async) {
      final h = _Harness();
      final src = _Source();
      h.sender.enqueue([_file('a', 5 * fileChunkSize, src)]);
      async.flushMicrotasks();
      src.ctrl.add(List.filled(5 * fileChunkSize, 0));
      async.flushMicrotasks();
      h.messages.add({'type': 'file_ack', 'id': 'other', 'seq': 0});
      h.messages.add({'type': 'clipboard', 'text': 'x', 'truncated': false});
      async.flushMicrotasks();
      expect(h.ofType('file_chunk').length, 4);
      expect(h.sender.transfers.single.ackedBytes, 0);
    });
  });

  test('notifies listeners as transfers change', () {
    fakeAsync((async) {
      final h = _Harness();
      var calls = 0;
      h.sender.addListener(() => calls++);
      h.sender.enqueue([_bytes('a', [1])]);
      async.flushMicrotasks();
      expect(calls, greaterThan(0));
    });
  });

  test('formatBytes matches the server', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(812), '812 B');
    expect(formatBytes(4096), '4.0 KB');
    expect(formatBytes(2411724), '2.3 MB');
    expect(formatBytes(1288490189), '1.2 GB');
  });
}
