import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Manages a persistent WebSocket connection to the Windows server.
///
/// Protocol
/// --------
/// All messages are UTF-8 JSON text frames:
///   {"type":"move",         "dx":<double>, "dy":<double>}
///   {"type":"click",        "button":"left"|"right"|"double"}
///   {"type":"scroll",       "dx":<double>, "dy":<double>}
///   {"type":"scroll_fling", "vx":<double>, "vy":<double>}
///   {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<double>}
///   {"type":"key",          "text":<String>}
///   {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
///                                    "volume_up"|"volume_down"|"mute"|
///                                    "app_prev"|"app_next"|"task_view"|
///                                    "desktop_prev"|"desktop_next"}
///   {"type":"drag",         "state":"start"|"end"}
///
/// Usage
/// -----
///   final ws = WebSocketService();
///   await ws.connect('192.168.1.10', 5000);  // throws on failure
///   ws.sendJson({"type":"click","button":"left"});
///   ws.disconnect();
class WebSocketService {
  WebSocket? _socket;
  bool _running = false;

  String? _host;
  int? _port;

  // Incremented every time a new authoritative connect is initiated.
  // Stale reconnect timers and orphaned socket callbacks check this and
  // bail out if they no longer match, preventing cascading duplicates.
  int _generation = 0;

  // How long to wait before a reconnect attempt after a drop
  static const _reconnectDelay = Duration(seconds: 2);

  // ── Connection state stream ────────────────────────────────────────────────

  final _stateController = StreamController<bool>.broadcast();

  /// Emits `true` when connected, `false` when disconnected / reconnecting.
  Stream<bool> get connectionState => _stateController.stream;

  bool get isConnected =>
      _socket != null &&
      _socket!.readyState == WebSocket.open &&
      _running;

  // ── Connect ────────────────────────────────────────────────────────────────

  /// Connects to `ws://[host]:[port]`.
  ///
  /// Throws [WebSocketException] / [SocketException] on initial failure so the
  /// caller can show an error message.  After that, reconnection is automatic.
  Future<void> connect(String host, int port) async {
    _host = host;
    _port = port;
    _running = true;
    await _doConnect(++_generation);
  }

  Future<void> _doConnect(int generation) async {
    // Close any socket that might still be open from a previous attempt.
    _closeSocket();

    final uri = 'ws://$_host:$_port';
    try {
      final sock = await WebSocket.connect(uri).timeout(
        const Duration(seconds: 6),
        onTimeout: () => throw TimeoutException('WebSocket connect timed out'),
      );

      // If superseded by a newer connect call, discard this socket immediately.
      if (generation != _generation || !_running) {
        sock.close();
        return;
      }

      _socket = sock;
      _socket!.pingInterval = const Duration(seconds: 20);

      _stateController.add(true);

      // Listen so disconnections and errors are detected immediately.
      // The server never sends data back in this protocol, so data events
      // are silently ignored.
      _socket!.listen(
        (_) {}, // ignore server → client frames (server sends nothing)
        onError: (_) => _onDisconnected(generation),
        onDone: () => _onDisconnected(generation),
        cancelOnError: false,
      );
    } catch (_) {
      if (generation != _generation) return; // stale — ignore
      _stateController.add(false);
      if (_running) _scheduleReconnect(generation);
      rethrow; // surface to caller only on *first* connect attempt
    }
  }

  // ── Send ───────────────────────────────────────────────────────────────────

  /// Encodes [data] as JSON and sends it as a text frame.
  ///
  /// Silently drops the packet when not connected (avoids exceptions in hot
  /// paths like the 120 Hz movement timer).
  void sendJson(Map<String, dynamic> data) {
    if (_socket == null || _socket!.readyState != WebSocket.open) return;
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
    _stateController.add(false);
  }

  void _closeSocket() {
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
    _stateController.add(false);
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
  }
}
