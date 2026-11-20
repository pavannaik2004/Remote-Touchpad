import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/device_identity.dart';
import 'package:remote_touchpad/services/websocket_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kNonce = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeaf';
const kToken =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

/// Minimal stand-in for the Python server's handshake.
class FakeServer {
  FakeServer(this.onAuth);

  /// Decides the reply to the client's first frame.
  final Map<String, dynamic> Function(Map<String, dynamic> frame) onAuth;

  late HttpServer _http;
  final frames = <Map<String, dynamic>>[];
  final sockets = <WebSocket>[];
  int connections = 0;

  int get port => _http.port;

  Future<void> start() async {
    _http = await HttpServer.bind('127.0.0.1', 0);
    _http.listen((req) async {
      final ws = await WebSocketTransformer.upgrade(req);
      connections++;
      sockets.add(ws);
      ws.add(jsonEncode({
        'type': 'challenge',
        'nonce': kNonce,
        'server_name': 'TEST-PC',
        'proto': 2,
      }));
      ws.listen((data) {
        final m = jsonDecode(data as String) as Map<String, dynamic>;
        frames.add(m);
        if (m['type'] == 'pair' || m['type'] == 'hello') {
          final reply = onAuth(m);
          ws.add(jsonEncode(reply));
          if (reply['type'] == 'auth_fail') ws.close(4401);
        }
      });
    });
  }

  Future<void> stop() async {
    for (final s in sockets) {
      await s.close();
    }
    await _http.close(force: true);
  }
}

void main() {
  late DeviceIdentity identity;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    identity = await DeviceIdentity.load(deviceName: 'Test Phone');
  });

  test('pair success stores token and a later hello uses it', () async {
    final server = FakeServer((m) => m['type'] == 'pair'
        ? {'type': 'auth_ok', 'token': kToken}
        : {'type': 'auth_ok'});
    await server.start();
    final ws = WebSocketService(identity: identity);

    await ws.connect('127.0.0.1', server.port, pin: '123456');
    expect(server.frames.single['type'], 'pair');
    expect(server.frames.single['pin'], '123456');
    expect(server.frames.single['device_id'], identity.deviceId);
    expect(server.frames.single['device_name'], 'Test Phone');
    expect(ws.serverName, 'TEST-PC');
    expect(ws.isConnected, isTrue);
    expect(identity.tokenFor('127.0.0.1', server.port), kToken);
    ws.disconnect();

    await ws.connect('127.0.0.1', server.port);
    final hello = server.frames.last;
    expect(hello['type'], 'hello');
    expect(hello['proof'], makeProof(kToken, kNonce));

    ws.dispose();
    await server.stop();
  });

  test('auth_fail bad_pin throws AuthException and does not reconnect',
      () async {
    final server =
        FakeServer((_) => {'type': 'auth_fail', 'reason': 'bad_pin'});
    await server.start();
    final ws = WebSocketService(identity: identity);
    final statuses = <ConnStatus>[];
    final sub = ws.status.listen(statuses.add);

    await expectLater(
      ws.connect('127.0.0.1', server.port, pin: '000000'),
      throwsA(isA<AuthException>()
          .having((e) => e.reason, 'reason', 'bad_pin')),
    );
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(server.connections, 1);
    expect(statuses.last, ConnStatus.unauthorized);
    expect(ws.isConnected, isFalse);

    await sub.cancel();
    ws.dispose();
    await server.stop();
  });

  test('unknown_device clears the stored token', () async {
    await identity.saveToken('127.0.0.1', 1, 'stale');
    final server =
        FakeServer((_) => {'type': 'auth_fail', 'reason': 'unknown_device'});
    await server.start();
    await identity.saveToken('127.0.0.1', server.port, kToken);
    final ws = WebSocketService(identity: identity);

    await expectLater(ws.connect('127.0.0.1', server.port),
        throwsA(isA<AuthException>()));
    expect(identity.tokenFor('127.0.0.1', server.port), isNull);
    expect(identity.tokenFor('127.0.0.1', 1), 'stale');

    ws.dispose();
    await server.stop();
  });

  test('frames after auth_ok are surfaced on messages', () async {
    final server = FakeServer((_) => {'type': 'auth_ok', 'token': kToken});
    await server.start();
    final ws = WebSocketService(identity: identity);
    final first = ws.messages.first;

    await ws.connect('127.0.0.1', server.port, pin: '123456');
    server.sockets.single.add(jsonEncode({'type': 'ping_test', 'n': 7}));
    expect(await first.timeout(const Duration(seconds: 3)),
        {'type': 'ping_test', 'n': 7});

    ws.dispose();
    await server.stop();
  });

  test('sendJson is dropped until the handshake completes', () async {
    final server = FakeServer((_) => {'type': 'auth_ok', 'token': kToken});
    await server.start();
    final ws = WebSocketService(identity: identity);
    // Fire packets while connecting; none may precede the pair frame.
    final pump = Timer.periodic(const Duration(milliseconds: 1), (_) {
      ws.sendJson({'type': 'move', 'dx': 1, 'dy': 1});
    });
    await ws.connect('127.0.0.1', server.port, pin: '123456');
    pump.cancel();
    expect(server.frames.first['type'], 'pair');

    ws.dispose();
    await server.stop();
  });
}
