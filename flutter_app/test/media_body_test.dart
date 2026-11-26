import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/widgets/media_body.dart';

void main() {
  late List<Map<String, dynamic>> sent;

  setUp(() => sent = []);

  Widget body() => MaterialApp(home: Scaffold(body: MediaBody(send: sent.add)));

  List<String> actions() => [
        for (final p in sent)
          if (p['type'] == 'action') p['name'] as String,
      ];

  Future<TestGesture> press(WidgetTester tester, String name) =>
      tester.startGesture(tester.getCenter(find.byKey(Key('media.$name'))));

  const names = [
    'media_prev',
    'media_play_pause',
    'media_next',
    'media_stop',
    'volume_down',
    'mute',
    'volume_up',
  ];

  for (final name in names) {
    testWidgets('$name sends its action on touch down', (tester) async {
      await tester.pumpWidget(body());
      final g = await press(tester, name);
      await tester.pump();
      expect(sent, [
        {'type': 'action', 'name': name},
      ]);
      await g.up();
    });
  }

  testWidgets('holding volume up repeats', (tester) async {
    await tester.pumpWidget(body());
    final g = await press(tester, 'volume_up');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(actions(), List.filled(4, 'volume_up'));
    await g.up();
  });

  testWidgets('holding play/pause fires once', (tester) async {
    await tester.pumpWidget(body());
    final g = await press(tester, 'media_play_pause');
    await tester.pump(const Duration(seconds: 1));
    expect(actions(), ['media_play_pause']);
    await g.up();
  });
}
