import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/widgets/press_button.dart';

void main() {
  late int downs;
  late int ups;

  setUp(() {
    downs = 0;
    ups = 0;
  });

  Widget button({bool repeat = false}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: PressButton(
                key: const Key('btn'),
                onDown: () => downs++,
                onUp: () => ups++,
                repeat: repeat,
                color: Colors.grey,
                child: const Text('B'),
              ),
            ),
          ),
        ),
      );

  Future<TestGesture> press(WidgetTester tester) =>
      tester.startGesture(tester.getCenter(find.byKey(const Key('btn'))));

  testWidgets('fires onDown once on touch down, onUp on lift', (tester) async {
    await tester.pumpWidget(button());
    final g = await press(tester);
    await tester.pump();
    expect(downs, 1);
    expect(ups, 0);
    await g.up();
    await tester.pump();
    expect(ups, 1);
  });

  testWidgets('cancel fires onUp', (tester) async {
    await tester.pumpWidget(button());
    final g = await press(tester);
    await tester.pump();
    await g.cancel();
    await tester.pump();
    expect(ups, 1);
  });

  testWidgets('repeat fires at 400 ms then every 100 ms', (tester) async {
    await tester.pumpWidget(button(repeat: true));
    final g = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 399));
    expect(downs, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(downs, 2);
    await tester.pump(const Duration(milliseconds: 200));
    expect(downs, 4);
    await g.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(downs, 4);
  });

  testWidgets('without repeat, holding fires once', (tester) async {
    await tester.pumpWidget(button());
    final g = await press(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(downs, 1);
    await g.up();
  });

  testWidgets('lifting after the button was removed does nothing',
      (tester) async {
    await tester.pumpWidget(button());
    final g = await press(tester);
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await g.up(); // still routed to the removed button's Listener
    await tester.pump();
    expect(ups, 0);
  });

  testWidgets('hiding the app stops the repeat', (tester) async {
    await tester.pumpWidget(button(repeat: true));
    final g = await press(tester);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 1));
    expect(downs, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await g.up();
  });

  testWidgets('dispose while held cancels the repeat', (tester) async {
    await tester.pumpWidget(button(repeat: true));
    await press(tester);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(downs, 1);
    expect(ups, 0);
  });
}
