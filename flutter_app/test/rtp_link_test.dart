import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/rtp_link.dart';

void main() {
  test('parses the server payload', () {
    expect(
      RtpLink.parse('rtp://192.168.1.10:5000?pin=482913&name=DESK-PC'),
      const RtpLink(
        host: '192.168.1.10',
        port: 5000,
        pin: '482913',
        name: 'DESK-PC',
      ),
    );
  });

  test('trims whitespace and accepts an upper-case scheme', () {
    final link = RtpLink.parse('  RTP://10.0.0.2:5001?pin=000123\n');
    expect(link?.host, '10.0.0.2');
    expect(link?.port, 5001);
    expect(link?.pin, '000123');
  });

  test('decodes the name', () {
    expect(
      RtpLink.parse('rtp://pc:5000?pin=123456&name=Pavan%27s%20PC')?.name,
      "Pavan's PC",
    );
    expect(RtpLink.parse('rtp://pc:5000?pin=123456&name=%E6%A1%8C')?.name, '桌');
  });

  test('pin and name are optional', () {
    final link = RtpLink.parse('rtp://pc.local:5000');
    expect(link, const RtpLink(host: 'pc.local', port: 5000));
    expect(link?.pin, isNull);
    expect(link?.name, isNull);
  });

  test('rejects other codes', () {
    const bad = [
      '',
      'hello',
      'https://192.168.1.10:5000?pin=123456',
      'rtp://:5000?pin=123456',
      'rtp://192.168.1.10?pin=123456',
      'rtp://192.168.1.10:0',
      'rtp://192.168.1.10:70000',
      'rtp://[::1]:5000',
      'rtp://192.168.1.10:5000?pin=12345',
      'rtp://192.168.1.10:5000?pin=1234567',
      'rtp://192.168.1.10:5000?pin=12a456',
      'rtp://192.168.1.10:5000?pin=١٢٣٤٥٦',
      'rtp://192.168.1.10:5000?name=%E6%A1',
    ];
    for (final raw in bad) {
      expect(RtpLink.parse(raw), isNull, reason: raw);
    }
  });
}
