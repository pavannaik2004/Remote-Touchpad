import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'device_identity.dart';

/// Why the PC refused this phone. [reason] is one of
/// `unknown_device` | `bad_pin` | `locked` | `bad_request`.
class AuthException implements Exception {
  const AuthException(this.reason);
  final String reason;

  @override
  String toString() => 'AuthException($reason)';
}

enum ConnStatus { connecting, connected, reconnecting, unauthorized, disconnected }

/// Manages a persistent, authenticated WebSocket connection to the Windows
/// server.
///
/// Protocol
/// --------
/// All messages are UTF-8 JSON text frames, in both directions.
///
/// ```text
/// Handshake (every connection, including reconnects):
///   S→C {"type":"challenge", "nonce":<hex32>, "server_name":<String>, "proto":2}
///   C→S {"type":"pair",  "device_id", "device_name", "pin":"123456"}   // first time
///    or {"type":"hello", "device_id", "device_name",
///        "proof": HMAC-SHA256(token, nonce)}                           // afterwards
///   S→C {"type":"auth_ok", "token":<hex64>}     // token only after "pair"
///    or {"type":"auth_fail", "reason":"unknown_device"|"bad_pin"|"locked"|
///                                     "bad_request"}  then the server closes
///
/// After auth_ok, phone → PC:
///   {"type":"move",         "dx":<double>, "dy":<double>}
///   {"type":"click",        "button":"left"|"right"|"double"}
///   {"type":"scroll",       "dx":<double>, "dy":<double>}
///   {"type":"scroll_fling", "vx":<double>, "vy":<double>}
///   {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<double>}
///   {"type":"key",          "text":<String>}
///   {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
///                                    "volume_up"|"volume_down"|"mute"|
///                                    "app_prev"|"app_next"|"task_view"|
///                                    "desktop_prev"|"desktop_next"|
///                                    "media_play_pause"|"media_next"|
///                                    "media_prev"|"media_stop"}
///   {"type":"drag",         "state":"start"|"end"}
///   {"type":"present",      "action":"next"|"prev"|"start"|"end"|"black"}
///   {"type":"laser",        "on":<bool>}
///   {"type":"hotkey",       "keys":[<String>, ...]}  // 1–4 distinct names from the
///                                    // PC's server/keys.py; pressed in order,
///                                    // released in reverse
///   {"type":"key_down",     "key":<String>}  // hold a key; re-sent every 0.5 s
///   {"type":"key_up",       "key":<String>}  // while held. The PC releases a
///                                    // key not refreshed for 1.5 s
///   {"type":"clipboard_set",   "text":<String>}  // phone text → PC clipboard
///   {"type":"clipboard_get"}                     // ask for the PC clipboard
///   {"type":"clipboard_watch", "on":<bool>}      // push PC copies to us
///   {"type":"file_start",  "id":<String>, "name":<String>, "size":<int>}
///   {"type":"file_chunk",  "id":<String>, "seq":<int>, "data":<base64>}
///   {"type":"file_end",    "id":<String>}
///   {"type":"file_cancel", "id":<String>}
///                    // services/file_sender.dart: ≤ 32 KB raw per chunk,
///                    // ≤ 4 unacked, 2 GiB max per file
///
/// After auth_ok, PC → phone:
///   {"type":"clipboard", "text":<String>, "truncated":<bool>}
///                    // answers clipboard_get ("" = no text on the PC) and is
///                    // pushed on each PC copy while watching. Both sides cut
///                    // clipboard frames to 64 KB, the PC's frame limit.
///   {"type":"file_ack",   "id":<String>, "seq":<int>}   // chunk written
///   {"type":"file_saved", "id":<String>, "name":<String>, "path":<String>}
///   {"type":"file_error", "id":<String>, "reason":"bad_request"|"too_large"|
///        "no_space"|"busy"|"bad_sequence"|"size_mismatch"|"write_failed"}
/// ```
/// PC → phone frames after auth_ok arrive on [messages].
///
/// Usage
/// -----
///   final ws = WebSocketService();
///   await ws.connect('192.168.1.10', 5000, pin: '123456'); // throws on failure
///   ws.sendJson({"type":"click","button":"left"});
///   ws.disconnect();
class WebSocketService {
  WebSocketService({DeviceIdentity? identity}) : _identity = identity;

  DeviceIdentity? _identity;
  WebSocket? _socket;
  bool _running = false;
  bool _authed = false;
  String? _pendingPin;

  String? _host;
  int? _port;

  /// The PC's name, from the last challenge.
  String? serverName;

  // Incremented every time a new authoritative connect is initiated.
  // Stale reconnect timers and orphaned socket callbacks check this and
  // bail out if they no longer match, preventing cascading duplicates.
  int _generation = 0;

  // How long to wait before a reconnect attempt after a drop
  static const _reconnectDelay = Duration(seconds: 2);
  static const _timeout = Duration(seconds: 6);

  // ── Streams ────────────────────────────────────────────────────────────────

  final _stateController = StreamController<bool>.broadcast();
  final _statusController = StreamController<ConnStatus>.broadcast();
  final _messageController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Emits `true` when connected, `false` when disconnected / reconnecting.
  Stream<bool> get connectionState => _stateController.stream;

  /// Finer-grained connection status, including [ConnStatus.unauthorized].
  Stream<ConnStatus> get status => _statusController.stream;

  /// PC → phone frames received after authentication.
  Stream<Map<String, dynamic>> get messages => _messageController.stream;

  bool get isConnected =>
      _socket != null &&
      _socket!.readyState == WebSocket.open &&
      _running &&
      _authed;

  void _emit(ConnStatus s) {
    if (!_statusController.isClosed) _statusController.add(s);
  }

  void _emitState(bool s) {
    if (!_stateController.isClosed) _stateController.add(s);
  }

  // ── Connect ────────────────────────────────────────────────────────────────

  /// Connects to `ws://[host]:[port]` and authenticates.
  ///
  /// With [pin], pairs this phone (the PC shows the PIN); without it, proves
  /// identity with the token saved at an earlier pairing.
  ///
  /// Throws [AuthException] when the PC refuses (no reconnect follows), or
  /// [WebSocketException] / [SocketException] / [TimeoutException] on network
  /// failure.  After the first success, reconnection is automatic.
  Future<void> connect(String host, int port, {String? pin}) async {
    _host = host;
    _port = port;
    _pendingPin = pin;
    _running = true;
    final generation = ++_generation;
    _identity ??= await DeviceIdentity.load();
    _emit(ConnStatus.connecting);
    await _doConnect(generation);
  }

  Future<void> _doConnect(int generation) async {
    // Close any socket that might still be open from a previous attempt.
    _closeSocket();

    final uri = 'ws://$_host:$_port';
    try {
      final sock = await WebSocket.connect(uri).timeout(
        _timeout,
        onTimeout: () => throw TimeoutException('WebSocket connect timed out'),
      );

      // If superseded by a newer connect call, discard this socket immediately.
      if (generation != _generation || !_running) {
        sock.close();
        return;
      }

      _socket = sock;
      _socket!.pingInterval = const Duration(seconds: 20);

      await _handshake(sock, generation).timeout(
        _timeout,
        onTimeout: () => throw TimeoutException('Handshake timed out'),
      );
      if (generation != _generation) return;

      _emitState(true);
      _emit(ConnStatus.connected);
    } on AuthException catch (e) {
      if (generation != _generation) return;
      if (e.reason == 'unknown_device') {
        await _identity!.clearToken(_host!, _port!);
      }
      _running = false;
      _closeSocket();
      _emitState(false);
      _emit(ConnStatus.unauthorized);
      rethrow;
    } catch (_) {
      if (generation != _generation) return; // stale — ignore
      _closeSocket();
      _emitState(false);
      if (_running) {
        _emit(ConnStatus.reconnecting);
        _scheduleReconnect(generation);
      }
      rethrow; // surface to caller only on *first* connect attempt
    }
  }

  /// Listens to [sock] for its whole life. Completes when `auth_ok` arrives;
  /// afterwards routes frames to [messages].
  Future<void> _handshake(WebSocket sock, int generation) {
    final done = Completer<void>();
    _authed = false;

    void fail(Object error) {
      if (!done.isCompleted) done.completeError(error);
    }

    sock.listen(
      (data) {
        if (generation != _generation) return;
        final msg = _decode(data);
        if (msg == null) return;

        if (_authed) {
          if (!_messageController.isClosed) _messageController.add(msg);
          return;
        }

        switch (msg['type']) {
          case 'challenge':
            serverName = msg['server_name'] as String?;
            _sendAuth(sock, msg['nonce'] as String? ?? '');
          case 'auth_ok':
            final token = msg['token'];
            final save = token is String
                ? _identity!.saveToken(_host!, _port!, token)
                : Future<void>.value();
            save.whenComplete(() {
              _pendingPin = null;
              _authed = true;
              if (!done.isCompleted) done.complete();
            });
          case 'auth_fail':
            fail(AuthException(msg['reason'] as String? ?? 'bad_request'));
        }
      },
      onError: (Object e) {
        if (done.isCompleted) {
          _onDisconnected(generation);
        } else {
          fail(e);
        }
      },
      onDone: () {
        if (done.isCompleted) {
          _onDisconnected(generation);
        } else {
          fail(const SocketException('Connection closed during handshake'));
        }
      },
      cancelOnError: false,
    );
    return done.future;
  }

  void _sendAuth(WebSocket sock, String nonce) {
    final id = _identity!;
    final base = {'device_id': id.deviceId, 'device_name': id.deviceName};
    final pin = _pendingPin;
    final Map<String, dynamic> frame;
    if (pin != null) {
      frame = {'type': 'pair', ...base, 'pin': pin};
    } else {
      final token = id.tokenFor(_host!, _port!);
      frame = {
        'type': 'hello',
        ...base,
        'proof': token == null ? '' : makeProof(token, nonce),
      };
    }
    sock.add(jsonEncode(frame));
  }

  static Map<String, dynamic>? _decode(dynamic data) {
    try {
      final text = data is String ? data : utf8.decode(data as List<int>);
      final v = jsonDecode(text);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  // ── Send ───────────────────────────────────────────────────────────────────

  /// Encodes [data] as JSON and sends it as a text frame.
  ///
  /// Silently drops the packet when not connected *or not yet authenticated*
  /// (avoids exceptions in hot paths like the 120 Hz movement timer, and a
  /// packet ahead of the handshake would make the server reject the phone).
  void sendJson(Map<String, dynamic> data) {
    if (!_authed || _socket == null || _socket!.readyState != WebSocket.open) {
      return;
    }
    try {
      _socket!.add(jsonEncode(data));
    } catch (_) {
      _onDisconnected();
    }
  }

  // ── Disconnect ─────────────────────────────────────────────────────────────

  void disconnect() {
    _running = false;
    _generation++; // invalidate any pending reconnect timers
    _closeSocket();
    _emitState(false);
    _emit(ConnStatus.disconnected);
  }

  void _closeSocket() {
    _authed = false;
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
  }

  void _onDisconnected([int? generation]) {
    // Ignore callbacks from sockets that have already been superseded.
    if (generation != null && generation != _generation) return;
    _closeSocket();
    if (!_running) return;
    _emitState(false);
    _emit(ConnStatus.reconnecting);
    _scheduleReconnect(_generation);
  }

  void _scheduleReconnect([int? generation]) {
    if (!_running) return;
    final gen = generation ?? _generation;
    Future.delayed(_reconnectDelay, () {
      if (_running && gen == _generation) {
        _doConnect(gen).catchError((_) {}); // errors are handled inside _doConnect
      }
    });
  }

  // ── Dispose ────────────────────────────────────────────────────────────────

  void dispose() {
    disconnect();
    _stateController.close();
    _statusController.close();
    _messageController.close();
  }
}
