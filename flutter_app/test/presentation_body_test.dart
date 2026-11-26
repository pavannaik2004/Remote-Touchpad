import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/widgets/presentation_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late TabsController tabs;
  late List<Map<String, dynamic>> sent;

  Future<void> setUpTabs([Map<String, Object> prefs = const {}]) async {
    SharedPreferences.setMockInitialValues(prefs);
    tabs = TabsController(await SharedPreferences.getInstance());
  }

  setUp(() async {
    sent = [];
    await setUpTabs();
  });

  Widget body({bool connected = true}) => MaterialApp(
        home: Scaffold(
          body: PresentationBody(
            send: sent.add,
            sensitivity: 1.5,
            connected: connected,
            tabs: tabs,
          ),
        ),
      );

  List<Map<String, dynamic>> laser() =>
      sent.where((p) => p['type'] == 'laser').toList();
  List<String> present() => [
        for (final p in sent)
          if (p['type'] == 'present') p['action'] as String,
      ];

  // Disposing the body stops TouchpadSurface's 120 Hz timer.
  Future<void> unmount(WidgetTester tester) =>
      tester.pumpWidget(const SizedBox());

  testWidgets('sends laser on at mount when the preference is on',
      (tester) async {
    await tester.pumpWidget(body());
    expect(laser(), [
      {'type': 'laser', 'on': true},
    ]);
    await unmount(tester);
  });

  testWidgets('sends no laser on at mount when the preference is off',
      (tester) async {
    await setUpTabs({'presentation.laser': false});
    await tester.pumpWidget(body());
    expect(laser(), isEmpty);
    await unmount(tester);
  });

  testWidgets('toggle flips the preference and sends the new state',
      (tester) async {
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('present.laser')));
    await tester.pump();
    expect(laser().last, {'type': 'laser', 'on': false});
    expect(tabs.laserOn, isFalse);
    await tester.tap(find.byKey(const Key('present.laser')));
    await tester.pump();
    expect(laser().last, {'type': 'laser', 'on': true});
    await unmount(tester);
  });

  testWidgets('dispose sends laser off', (tester) async {
    await tester.pumpWidget(body());
    await unmount(tester);
    expect(laser().last, {'type': 'laser', 'on': false});
  });

  testWidgets('reconnect re-sends laser on', (tester) async {
    await tester.pumpWidget(body());
    await tester.pumpWidget(body(connected: false));
    expect(laser(), hasLength(1));
    await tester.pumpWidget(body(connected: true));
    expect(laser(), [
      {'type': 'laser', 'on': true},
      {'type': 'laser', 'on': true},
    ]);
    await unmount(tester);
  });

  testWidgets('reconnect with the laser off sends nothing', (tester) async {
    await setUpTabs({'presentation.laser': false});
    await tester.pumpWidget(body(connected: false));
    await tester.pumpWidget(body(connected: true));
    expect(laser(), isEmpty);
    await unmount(tester);
  });

  testWidgets('each button sends its present action', (tester) async {
    await tester.pumpWidget(body());
    for (final k in ['next', 'prev', 'start', 'black', 'end']) {
      await tester.tap(find.byKey(Key('present.$k')));
      await tester.pump();
    }
    expect(present(), ['next', 'prev', 'start', 'black', 'end']);
    await unmount(tester);
  });

  testWidgets('Prev/Next fire on touch down', (tester) async {
    await tester.pumpWidget(body());
    final g = await tester
        .startGesture(tester.getCenter(find.byKey(const Key('present.next'))));
    await tester.pump();
    expect(present(), ['next']);
    await g.up();
    await tester.pump();
    expect(present(), ['next']); // not again on lift
    await unmount(tester);
  });

  testWidgets('landscape layout builds every control', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(body());
    for (final k in ['prev', 'next', 'start', 'black', 'end', 'laser']) {
      expect(find.byKey(Key('present.$k')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
}
