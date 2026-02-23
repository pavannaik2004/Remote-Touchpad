import 'dart:async';
import 'dart:io';

/// Listens on UDP port 5001 for server discovery beacons.
///
/// The Windows server broadcasts its IP every 2 seconds.
/// This service collects distinct discovered IPs and surfaces them
/// as a stream. Times out after [timeout] with whatever was found.
class UdpDiscoveryService {
  static const int _udpPort = 5001;

  /// Scans for [timeout] and yields each new unique server IP discovered.
  ///
  /// The returned stream closes after [timeout] elapses or [stop] is called.
  Stream<String> discover({
    Duration timeout = const Duration(seconds: 10),
  }) async* {
    RawDatagramSocket? udp;
    try {
      udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _udpPort);
      udp.broadcastEnabled = true;
    } catch (_) {
      // UDP bind failure (e.g. port already in use) — just stream nothing
      return;
    }

    final seen = <String>{};
    final deadline = DateTime.now().add(timeout);
    _socket = udp;

    while (DateTime.now().isBefore(deadline) && !_stopped) {
      final event = await udp.first
          .timeout(
            const Duration(milliseconds: 500),
            onTimeout: () => RawSocketEvent.closed,
          )
          .catchError((_) => RawSocketEvent.closed);

      if (_stopped) break;
      if (event == RawSocketEvent.read) {
        final dg = udp.receive();
        if (dg != null) {
          // Beacon format: "REMOTE_TOUCHPAD:192.168.1.42:5000"
          final raw = String.fromCharCodes(dg.data).trim();
          String resolved;
          final parts = raw.split(':');
          if (parts.length >= 3 && parts[0] == 'REMOTE_TOUCHPAD') {
            resolved = parts[1]; // extract IP from beacon
          } else if (raw.isNotEmpty && !raw.contains('REMOTE_TOUCHPAD')) {
            resolved = raw; // legacy: raw IP string
          } else {
            resolved = dg.address.address; // fallback to sender address
          }
          if (resolved.isNotEmpty && seen.add(resolved)) {
            yield resolved;
          }
        }
      }
    }

    udp.close();
    _socket = null;
  }

  RawDatagramSocket? _socket;
  bool _stopped = false;

  void stop() {
    _stopped = true;
    _socket?.close();
    _socket = null;
  }

  void reset() {
    _stopped = false;
  }
}
