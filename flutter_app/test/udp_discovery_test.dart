import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/udp_discovery_service.dart';

void main() {
  test('4-part beacon yields ip and hostname', () {
    final s = parseBeacon('REMOTE_TOUCHPAD:192.168.1.42:5000:MY-PC', '9.9.9.9')!;
    expect(s.ip, '192.168.1.42');
    expect(s.name, 'MY-PC');
  });

  test('legacy 3-part beacon yields ip with no name', () {
    final s = parseBeacon('REMOTE_TOUCHPAD:192.168.1.42:5000', '9.9.9.9')!;
    expect(s.ip, '192.168.1.42');
    expect(s.name, isNull);
  });

  test('raw ip string is used as the ip', () {
    final s = parseBeacon('192.168.1.7', '9.9.9.9')!;
    expect(s.ip, '192.168.1.7');
    expect(s.name, isNull);
  });

  test('malformed beacon falls back to sender address', () {
    final s = parseBeacon('REMOTE_TOUCHPAD', '10.0.0.3')!;
    expect(s.ip, '10.0.0.3');
  });

  test('empty name field is treated as no name', () {
    final s = parseBeacon('REMOTE_TOUCHPAD:192.168.1.42:5000:', '9.9.9.9')!;
    expect(s.name, isNull);
  });

  test('empty payload is ignored', () {
    expect(parseBeacon('', ''), isNull);
  });
}
