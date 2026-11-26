import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/widgets/dpad.dart';

Set<String> _dirs(double x, double y) => dpadDirections(
      Offset(x, y),
      100,
      up: 'up',
      down: 'down',
      left: 'left',
      right: 'right',
    );

void main() {
  test('8-way directions, screen y pointing down', () {
    expect(_dirs(0, -50), {'up'});
    expect(_dirs(50, -50), {'up', 'right'});
    expect(_dirs(-50, 50), {'down', 'left'});
    expect(_dirs(50, 0), {'right'});
    expect(_dirs(0, 50), {'down'});
  });

  test('the dead zone holds nothing', () {
    expect(_dirs(10, 0), isEmpty);
    expect(_dirs(0, 0), isEmpty);
  });

  test('beyond the radius still counts', () {
    expect(_dirs(-200, 0), {'left'});
  });

  testWidgets('sliding between directions releases the old key first',
      (tester) async {
    final events = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 200,
            height: 200,
            child: DPad(
              key: const Key('pad'),
              up: 'up',
              down: 'down',
              left: 'left',
              right: 'right',
              onDown: (k) => events.add('down:$k'),
              onUp: (k) => events.add('up:$k'),
            ),
          ),
        ),
      ),
    ));
    final centre = tester.getCenter(find.byKey(const Key('pad')));
    final g = await tester.startGesture(centre + const Offset(0, -60));
    await tester.pump();
    await g.moveTo(centre + const Offset(60, 0));
    await tester.pump();
    await g.up();
    await tester.pump();
    expect(events, ['down:up', 'up:up', 'down:right', 'up:right']);
  });

  testWidgets('lifting after the pad was removed does nothing',
      (tester) async {
    final events = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 200,
          height: 200,
          child: DPad(
            key: const Key('pad'),
            up: 'up',
            down: 'down',
            left: 'left',
            right: 'right',
            onDown: (k) => events.add('down:$k'),
            onUp: (k) => events.add('up:$k'),
          ),
        ),
      ),
    ));
    final centre = tester.getCenter(find.byKey(const Key('pad')));
    final g = await tester.startGesture(centre + const Offset(0, -60));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await g.up();
    await tester.pump();
    expect(events, ['down:up']);
  });
}
