import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/device_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Shared with windows_server/tests/test_auth.py — both sides must agree.
const kToken =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const kNonce = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeaf';
const kProof =
    'b1489727b2602a0e047cb237580a4c795aaf9023c5bc6b0b865c7fa17e0a2367';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('makeProof matches the shared server vector', () {
    expect(makeProof(kToken, kNonce), kProof);
  });

  test('deviceId is 32 hex chars and stable across loads', () async {
    final a = await DeviceIdentity.load(deviceName: 'Test');
    final b = await DeviceIdentity.load(deviceName: 'Test');
    expect(a.deviceId, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(b.deviceId, a.deviceId);
    expect(a.deviceName, 'Test');
  });

  test('tokens are saved, read and cleared per host:port', () async {
    final id = await DeviceIdentity.load(deviceName: 'Test');
    expect(id.tokenFor('10.0.0.5', 5000), isNull);
    await id.saveToken('10.0.0.5', 5000, kToken);
    expect(id.tokenFor('10.0.0.5', 5000), kToken);
    expect(id.tokenFor('10.0.0.5', 5001), isNull);

    final reloaded = await DeviceIdentity.load(deviceName: 'Test');
    expect(reloaded.tokenFor('10.0.0.5', 5000), kToken);

    await reloaded.clearToken('10.0.0.5', 5000);
    expect(reloaded.tokenFor('10.0.0.5', 5000), isNull);
  });
}
