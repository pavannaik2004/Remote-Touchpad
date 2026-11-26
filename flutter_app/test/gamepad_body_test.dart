import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/widgets/gamepad_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_keys.dart';

Map<String, dynamic> _down(String k) => {'type': 'key_down', 'key': k};
Map<String, dynamic> _up(String k) => {'type': 'key_up', 'key': k};

void main() {
  late List<Map<String, dynamic>> sent;
  late TabsController tabs;

  setUp(() async {
    sent = [];
    SharedPreferences.setMockInitialValues({});
    tabs = TabsController(await SharedPreferences.getInstance());
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2000, 1000); // landscape
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: GamepadBody(send: sent.add, tabs: tabs)),
    ));
  }

  Future<TestGesture> hold(WidgetTester tester, String key) async {
    final g = await tester
        .startGesture(tester.getCenter(find.byKey(Key('gamepad.btn.$key'))));
    await tester.pump();
    return g;
  }

  Offset dpadUp(WidgetTester tester) {
    final r = tester.getRect(find.byKey(const Key('gamepad.dpad')));
    return r.center - Offset(0, r.shortestSide * 0.4);
  }

  test('every key of both layouts is one the PC accepts', () {
    for (final layout in GamepadLayout.values) {
      expect(gamepadKeys(layout).toSet().difference(serverKeys), isEmpty);
    }
  });

  testWidgets('holding a button sends key_down, lifting sends key_up',
      (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    expect(sent, [_down('space')]);
    await g.up();
    await tester.pump();
    expect(sent, [_down('space'), _up('space')]);
  });

  testWidgets('heartbeat every 500 ms only while a key is held',
      (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    await tester.pump(const Duration(milliseconds: 500));
    expect(sent, [_down('space'), _down('space')]);
    await g.up();
    await tester.pump();
    sent.clear();
    await tester.pump(const Duration(seconds: 2));
    expect(sent, isEmpty);
  });

  testWidgets('two fingers hold two keys; lifting one keeps the other',
      (tester) async {
    await pump(tester);
    final a = await hold(tester, 'space');
    final b = await tester.startGesture(dpadUp(tester));
    await tester.pump();
    expect(sent, [_down('space'), _down('up')]);
    await a.up();
    await tester.pump();
    expect(sent.last, _up('space'));
    expect(sent.where((p) => p['type'] == 'key_up'), [_up('space')]);
    await b.up();
    await tester.pump();
    expect(sent.last, _up('up'));
  });

  testWidgets('a finger that slides off a button still releases it',
      (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    await g.moveBy(const Offset(0, 400));
    await tester.pump();
    await g.up();
    await tester.pump();
    expect(sent.last, _up('space'));
  });

  testWidgets('unmounting while a key is held releases it', (tester) async {
    await pump(tester);
    await hold(tester, 'x');
    await tester.pumpWidget(const SizedBox());
    expect(sent.last, _up('x'));
  });

  testWidgets('switching layout releases held keys first', (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    await tester.tap(find.byKey(const Key('gamepad.layout.wasd')));
    await tester.pump();
    expect(sent, [_down('space'), _up('space')]);
    expect(tabs.gamepadLayout, GamepadLayout.wasd);
    expect(find.byKey(const Key('gamepad.btn.e')), findsOneWidget);
    await g.up();
    await tester.pump(const Duration(seconds: 1));
    expect(sent, [_down('space'), _up('space')]);
  });

  // On a device, hiding the app disables frames *before* observers hear about
  // it, so the shell's setState never rebuilds and the body is not dropped.
  // The body must let go on its own, without waiting for a frame.
  testWidgets('hiding the app releases held keys and stops the heartbeat',
      (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(sent, [_down('space'), _up('space')]); // no pump needed
    await tester.pump(const Duration(seconds: 2));
    expect(sent, [_down('space'), _up('space')]); // no heartbeat while hidden

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await g.up();
    await tester.pump();
    expect(sent, [_down('space'), _up('space')]);
  });
}
