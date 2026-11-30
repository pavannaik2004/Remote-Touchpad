import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/services/gyro_service.dart';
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

  testWidgets('locks landscape while mounted and restores all on dispose',
      (tester) async {
    final orientations = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientations.add(call.arguments as List<Object?>);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await pump(tester);
    expect(orientations, [
      ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'],
    ]);
    await tester.pumpWidget(const SizedBox());
    expect(orientations.last, hasLength(DeviceOrientation.values.length));
  });

  testWidgets('every button of both layouts is on screen and holds its key',
      (tester) async {
    await pump(tester);
    for (final layout in GamepadLayout.values) {
      await tester.tap(find.byKey(Key('gamepad.layout.${layout.name}')));
      await tester.pump();
      for (final k in gamepadKeys(layout).skip(4)) {
        sent.clear();
        final g = await hold(tester, k);
        await g.up();
        await tester.pump();
        expect(sent, [_down(k), _up(k)], reason: '${layout.name}: $k');
      }
    }
    // Touch effects fade out and their ticker stops.
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  for (final size in const [Size(700, 330), Size(330, 640)]) {
    testWidgets('lays out without overflow at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final layout in GamepadLayout.values) {
        tabs.setGamepadLayout(layout);
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: GamepadBody(send: sent.add, tabs: tabs)),
        ));
        expect(tester.takeException(), isNull);
      }
    });
  }

  group('gyro mouse', () {
    late List<_FakeGyro> gyros;

    Future<void> pumpGyro(WidgetTester tester) async {
      gyros = [];
      tester.view.physicalSize = const Size(2000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: GamepadBody(
            send: sent.add,
            tabs: tabs,
            gyroFactory: () {
              final g = _FakeGyro();
              gyros.add(g);
              return g;
            },
          ),
        ),
      ));
    }

    testWidgets('off by default; the toggle starts it and tilting moves',
        (tester) async {
      await pumpGyro(tester);
      expect(gyros, isEmpty);

      await tester.tap(find.byKey(const Key('gamepad.gyro')));
      await tester.pump();
      expect(tabs.gamepadGyro, isTrue);
      expect(gyros, hasLength(1));
      expect(gyros.single.started, isTrue);
      expect(gyros.single.isLandscape, isTrue);
      expect(gyros.single.sensitivity, tabs.gamepadGyroSensitivity);

      gyros.single.emit(3, -2);
      await tester.pump();
      expect(sent.last, {'type': 'move', 'dx': 3.0, 'dy': -2.0});

      await tester.tap(find.byKey(const Key('gamepad.gyro')));
      await tester.pump();
      expect(gyros.single.disposed, isTrue);
    });

    testWidgets('invert and sensitivity apply live', (tester) async {
      tabs.setGamepadGyro(true);
      await pumpGyro(tester);
      tabs
        ..setGamepadGyroInvertX(true)
        ..setGamepadGyroInvertY(true)
        ..setGamepadGyroSensitivity(2.5);
      await tester.pump();
      expect(gyros.single.sensitivity, 2.5);
      gyros.single.emit(3, -2);
      await tester.pump();
      expect(sent.last, {'type': 'move', 'dx': -3.0, 'dy': 2.0});
    });

    testWidgets('stops while hidden, resumes on show, stops on dispose',
        (tester) async {
      tabs.setGamepadGyro(true);
      await pumpGyro(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(gyros.single.disposed, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(gyros, hasLength(2));
      expect(gyros.last.started, isTrue);

      await tester.pumpWidget(const SizedBox());
      expect(gyros.last.disposed, isTrue);
    });
  });

  testWidgets('the settings button opens the gamepad settings sheet',
      (tester) async {
    await pump(tester);
    final g = await hold(tester, 'space');
    await tester.tap(find.byKey(const Key('gamepad.settings')));
    await tester.pumpAndSettle();
    expect(find.text('Gamepad settings'), findsOneWidget);

    // Changing the layout from the sheet releases what is held.
    await tester.tap(find.byKey(const Key('settings.gamepad.layout.wasd')));
    await tester.pump();
    expect(tabs.gamepadLayout, GamepadLayout.wasd);
    expect(sent, [_down('space'), _up('space')]);
    await g.up();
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

class _FakeGyro implements GyroService {
  final _deltas = StreamController<(int, int)>.broadcast();
  bool started = false;
  bool disposed = false;

  @override
  double sensitivity = 0;

  @override
  bool isLandscape = false;

  @override
  Stream<(int, int)> get deltas => _deltas.stream;

  @override
  void start() => started = true;

  @override
  void stop() {}

  @override
  void dispose() {
    disposed = true;
    _deltas.close();
  }

  void emit(int dx, int dy) => _deltas.add((dx, dy));
}
