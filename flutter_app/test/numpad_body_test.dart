import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/widgets/numpad_body.dart';

import 'server_keys.dart';

void main() {
  late List<Map<String, dynamic>> sent;

  setUp(() => sent = []);

  Widget body() =>
      MaterialApp(home: Scaffold(body: NumpadBody(send: sent.add)));

  Future<TestGesture> press(WidgetTester tester, String name) =>
      tester.startGesture(tester.getCenter(find.byKey(Key('numpad.$name'))));

  List<String> keysSent() => [
        for (final p in sent)
          if (p['type'] == 'hotkey') ...(p['keys'] as List).cast<String>(),
      ];

  test('the numpad has 18 keys, all accepted by the PC', () {
    expect(numpadKeys.length, 18);
    expect(numpadKeys.toSet().difference(serverKeys), isEmpty);
  });

  for (final name in numpadKeys) {
    testWidgets('$name sends a one-key hotkey on touch down', (tester) async {
      await tester.pumpWidget(body());
      final g = await press(tester, name);
      await tester.pump();
      expect(sent, [
        {
          'type': 'hotkey',
          'keys': [name],
        },
      ]);
      await g.up();
    });
  }

  testWidgets('holding backspace repeats', (tester) async {
    await tester.pumpWidget(body());
    final g = await press(tester, 'backspace');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(keysSent(), List.filled(4, 'backspace'));
    await g.up();
  });

  testWidgets('holding a digit fires once', (tester) async {
    await tester.pumpWidget(body());
    final g = await press(tester, 'num5');
    await tester.pump(const Duration(seconds: 1));
    expect(keysSent(), ['num5']);
    await g.up();
  });
}
