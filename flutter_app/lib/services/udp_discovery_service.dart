import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// A PC found on the LAN. [name] is its hostname when the beacon carries one.
class DiscoveredServer {
  const DiscoveredServer(this.ip, [this.name]);
  final String ip;
  final String? name;
}

/// Parses a discovery datagram.
///
/// Beacon format: `REMOTE_TOUCHPAD:<ip>:<port>[:<hostname>]` (older servers
/// omit the hostname). A bare IP string is accepted as a legacy beacon; any
/// other payload falls back to [senderIp]. Returns null when no IP results.
DiscoveredServer? parseBeacon(String raw, String senderIp) {
  raw = raw.trim();
  final parts = raw.split(':');
  if (parts.length >= 3 && parts[0] == 'REMOTE_TOUCHPAD') {
    final name = parts.length >= 4 && parts[3].isNotEmpty ? parts[3] : null;
    return parts[1].isEmpty ? null : DiscoveredServer(parts[1], name);
  }
  final ip = raw.isNotEmpty && !raw.contains('REMOTE_TOUCHPAD') ? raw : senderIp;
  return ip.isEmpty ? null : DiscoveredServer(ip);
}

/// Listens on UDP port 5001 for server discovery beacons.
///
/// The Windows server broadcasts its IP every 2 seconds.
/// This service collects distinct discovered IPs and surfaces them
/// as a stream. Times out after [timeout] with whatever was found.
class UdpDiscoveryService {
  static const int _udpPort = 5001;
  static const _channel = MethodChannel('com.remotetouchpad/multicast_lock');

  /// Acquire Android multicast lock so broadcast UDP packets are
  /// not filtered by the WiFi chipset. No-op on non-Android platforms.
  static Future<void> _acquireLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('acquire');
    } catch (_) {}
  }

  static Future<void> _releaseLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('release');
    } catch (_) {}
  }

  /// Scans for [timeout] and yields each new unique server discovered.
  ///
  /// The returned stream closes after [timeout] elapses or [stop] is called.
  Stream<DiscoveredServer> discover({
    Duration timeout = const Duration(seconds: 5),
  }) {
    // Use a StreamController so we can subscribe to the socket with a single
    // .listen() call. The previous async* / udp.first-in-a-loop pattern was
    // broken because RawDatagramSocket is single-subscription: after the first
    // .first cancels the subscription the socket stops dispatching events.
    final controller = StreamController<DiscoveredServer>();

    () async {
      await _acquireLock();

      // Retry bind up to 3 times.
      RawDatagramSocket? udp;
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _udpPort);
          udp.broadcastEnabled = true;
          break;
        } catch (_) {
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
        }
      }

      if (udp == null || _stopped) {
        await _releaseLock();
        if (!controller.isClosed) controller.close();
        return;
      }

      _socket = udp;
      final seen = <String>{};
      StreamSubscription<RawSocketEvent>? sub;
      Timer? timer;

      void closeAll() {
        timer?.cancel();
        timer = null;
        sub?.cancel();
        try {
          udp?.close();
        } catch (_) {}
        _socket = null;
        _releaseLock();
        if (!controller.isClosed) controller.close();
      }

      // Single subscription — correct way to read from a RawDatagramSocket.
      sub = udp.listen(
        (event) {
          if (event == RawSocketEvent.read) {
            final dg = udp!.receive();
            if (dg != null) {
              final server = parseBeacon(
                String.fromCharCodes(dg.data),
                dg.address.address,
              );
              if (server != null && seen.add(server.ip)) {
                if (!controller.isClosed) controller.add(server);
              }
            }
          } else if (event == RawSocketEvent.closed) {
            closeAll();
          }
        },
        onError: (_) => closeAll(),
        onDone: closeAll,
      );

      // Close everything after [timeout].
      timer = Timer(timeout, () {
        if (!controller.isClosed) closeAll();
      });
    }();

    return controller.stream;
  }

  RawDatagramSocket? _socket;
  bool _stopped = false;

  void stop() {
    _stopped = true;
    _socket?.close();
    _socket = null;
    _releaseLock();
  }

  void reset() {
    _stopped = false;
  }
}
