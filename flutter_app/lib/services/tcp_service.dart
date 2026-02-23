import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Manages a persistent TCP connection to the Windows server.
///
/// Usage:
///   final svc = TcpService();
///   await svc.connect('192.168.1.10', 5000);
///   svc.send('CLICK:LEFT');
///   svc.disconnect();
class TcpService {
  Socket? _socket;
  bool _running = false;
  bool _reconnecting = false;

  String? _host;
  int? _port;

  // ── State stream ────────────────────────────────────────────────────────────

  final _stateController = StreamController<bool>.broadcast();

  /// `true` = connected, `false` = disconnected/reconnecting.
  Stream<bool> get connectionState => _stateController.stream;

  bool get isConnected => _socket != null && _running;

  // ── Connect ─────────────────────────────────────────────────────────────────

  /// Connects to [host]:[port] and starts the read loop.
  /// Throws [SocketException] on failure (caller should handle for UI feedback).
  Future<void> connect(String host, int port) async {
    _host = host;
    _port = port;
    _running = true;
    await _doConnect();
  }

  Future<void> _doConnect() async {
    try {
      _socket = await Socket.connect(
        _host!,
        _port!,
        timeout: const Duration(seconds: 5),
      );
      _socket!.encoding = utf8;
      _stateController.add(true);

      // Read loop — server never sends data back in this protocol,
      // but we listen so that socket errors/closures are detected immediately.
      _socket!.listen(
        (_) {}, // ignore any server data
        onError: (_) => _onDisconnected(),
        onDone: _onDisconnected,
        cancelOnError: false,
      );
    } on SocketException {
      _stateController.add(false);
      if (_running) _scheduleReconnect();
      rethrow;
    }
  }

  // ── Send ────────────────────────────────────────────────────────────────────

  /// Sends a single command string followed by a newline.
  /// Silently drops the command if not connected.
  void send(String command) {
    if (_socket == null) return;
    try {
      _socket!.write('$command\n');
    } catch (_) {
      _onDisconnected();
    }
  }

  // ── Disconnect ──────────────────────────────────────────────────────────────

  void disconnect() {
    _running = false;
    _closeSocket();
    _stateController.add(false);
  }

  void _closeSocket() {
    try {
      _socket?.destroy();
    } catch (_) {}
    _socket = null;
  }

  void _onDisconnected() {
    _closeSocket();
    if (!_running) return;
    _stateController.add(false);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_reconnecting || !_running) return;
    _reconnecting = true;
    Future.delayed(const Duration(seconds: 2), () async {
      _reconnecting = false;
      if (_running && _host != null && _port != null) {
        try {
          await _doConnect();
        } catch (_) {}
      }
    });
  }

  // ── Dispose ─────────────────────────────────────────────────────────────────

  void dispose() {
    disconnect();
    _stateController.close();
  }
}
