import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<TabsController> _controller([Map<String, Object> prefs = const {}]) async {
  SharedPreferences.setMockInitialValues(prefs);
  return TabsController(await SharedPreferences.getInstance());
}

/// A second controller over the same (mock) store — what an app restart sees.
Future<TabsController> _restart() async =>
    TabsController(await SharedPreferences.getInstance());

void main() {
  test('defaults to a single active touchpad tab', () async {
    final c = await _controller();
    expect(c.tabs, [TabKind.touchpad]);
    expect(c.active, TabKind.touchpad);
    expect(c.available,
        TabKind.values.where((k) => k != TabKind.touchpad).toList());
  });

  test('open appends, selects, and is idempotent', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.open(TabKind.airMouse);
    expect(c.tabs, [TabKind.touchpad, TabKind.airMouse]);
    expect(c.active, TabKind.airMouse);
    expect(
        c.available,
        TabKind.values
            .where((k) => k != TabKind.touchpad && k != TabKind.airMouse)
            .toList());
  });

  test('select switches between open tabs', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.select(TabKind.touchpad);
    expect(c.active, TabKind.touchpad);
  });

  test('select ignores a kind that is not open', () async {
    final c = await _controller();
    c.select(TabKind.airMouse);
    expect(c.active, TabKind.touchpad);
    expect(c.tabs, [TabKind.touchpad]);
  });

  test('closing the active tab selects its neighbour', () async {
    final a = await _controller();
    a.open(TabKind.airMouse); // active airMouse (last)
    a.close(TabKind.airMouse);
    expect(a.active, TabKind.touchpad);

    final b = await _controller();
    b.open(TabKind.airMouse);
    b.select(TabKind.touchpad); // active touchpad (first)
    b.close(TabKind.touchpad);
    expect(b.tabs, [TabKind.airMouse]);
    expect(b.active, TabKind.airMouse);
  });

  test('closing an inactive tab keeps the active one', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.close(TabKind.touchpad);
    expect(c.active, TabKind.airMouse);
  });

  test('closing the last tab leaves a fresh touchpad', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.close(TabKind.touchpad);
    c.close(TabKind.airMouse);
    expect(c.tabs, [TabKind.touchpad]);
    expect(c.active, TabKind.touchpad);
  });

  test('closeAll leaves a single touchpad', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.closeAll();
    expect(c.tabs, [TabKind.touchpad]);
    expect(c.active, TabKind.touchpad);
  });

  test('state survives a restart', () async {
    final c = await _controller();
    c.open(TabKind.airMouse);
    c.setSensitivity(TabKind.airMouse, 2.2);

    final r = await _restart();
    expect(r.tabs, [TabKind.touchpad, TabKind.airMouse]);
    expect(r.active, TabKind.airMouse);
    expect(r.sensitivity(TabKind.airMouse), 2.2);
  });

  test('unknown and duplicate kinds in prefs are dropped', () async {
    final c = await _controller({
      'tabs.open': ['teleport', 'airMouse', 'airMouse'],
      'tabs.active': 'teleport',
    });
    expect(c.tabs, [TabKind.airMouse]);
    expect(c.active, TabKind.airMouse);

    final d = await _controller({
      'tabs.open': ['teleport'],
    });
    expect(d.tabs, [TabKind.touchpad]);
    expect(d.active, TabKind.touchpad);
  });

  test('sensitivity defaults per kind', () async {
    final c = await _controller();
    expect(c.sensitivity(TabKind.touchpad), 1.5);
    expect(c.sensitivity(TabKind.airMouse), 1.5);
  });

  test("sensitivity is clamped to the kind's range", () async {
    final c = await _controller({
      'sensitivity.touchpad': 9.0,
      'sensitivity.airMouse': 0.01,
    });
    expect(c.sensitivity(TabKind.touchpad), 3.0);
    expect(c.sensitivity(TabKind.airMouse), 0.2);

    c.setSensitivity(TabKind.touchpad, 0.0);
    expect(c.sensitivity(TabKind.touchpad), 0.3);
  });

  test('mutators notify listeners only on change', () async {
    final c = await _controller();
    var calls = 0;
    c.addListener(() => calls++);

    c.select(TabKind.touchpad); // already active
    c.select(TabKind.airMouse); // not open
    expect(calls, 0);

    c.open(TabKind.airMouse);
    expect(calls, 1);
  });

  test('laserOn defaults to true and persists', () async {
    final c = await _controller();
    expect(c.laserOn, isTrue);
    c.setLaserOn(false);
    expect(c.laserOn, isFalse);
    expect((await _restart()).laserOn, isFalse);
  });

  test('corrupt laser pref reads as true', () async {
    final c = await _controller({'presentation.laser': 'yes'});
    expect(c.laserOn, isTrue);
  });

  test('presentation tab restores after restart', () async {
    final c = await _controller();
    c.open(TabKind.presentation);
    final r = await _restart();
    expect(r.tabs, contains(TabKind.presentation));
    expect(r.active, TabKind.presentation);
  });

  test('only cursor tabs have a sensitivity', () async {
    expect(TabKind.touchpad.movesCursor, isTrue);
    expect(TabKind.airMouse.movesCursor, isTrue);
    expect(TabKind.presentation.movesCursor, isTrue);
    expect(TabKind.media.movesCursor, isFalse);
  });

  test('media tab restores after restart', () async {
    final c = await _controller();
    c.open(TabKind.media);
    final r = await _restart();
    expect(r.tabs, contains(TabKind.media));
    expect(r.active, TabKind.media);
  });

  test('gamepad layout defaults to arrows and persists', () async {
    final c = await _controller();
    expect(c.gamepadLayout, GamepadLayout.arrows);
    c.setGamepadLayout(GamepadLayout.wasd);
    expect((await _restart()).gamepadLayout, GamepadLayout.wasd);
  });

  test('corrupt gamepad layout reads as arrows', () async {
    for (final bad in <Object>['sideways', 5]) {
      final c = await _controller({'gamepad.layout': bad});
      expect(c.gamepadLayout, GamepadLayout.arrows);
    }
  });

  test('clipboard is a button-only kind', () {
    expect(TabKind.clipboard.movesCursor, isFalse);
    expect(TabKind.clipboard.name, 'clipboard');
  });

  test('clipboard auto-receive defaults on and persists', () async {
    final c = await _controller();
    expect(c.clipboardAutoReceive, isTrue);
    var calls = 0;
    c.addListener(() => calls++);
    c.setClipboardAutoReceive(false);
    expect(c.clipboardAutoReceive, isFalse);
    expect(calls, 1);
    expect((await _restart()).clipboardAutoReceive, isFalse);
  });

  test('corrupt auto-receive pref reads as on', () async {
    final c = await _controller({'clipboard.auto': 'no'});
    expect(c.clipboardAutoReceive, isTrue);
  });

  test('sendFile is a button-only kind', () {
    expect(TabKind.sendFile.movesCursor, isFalse);
    expect(TabKind.sendFile.name, 'sendFile');
    expect(TabKind.sendFile.label, 'Send file');
  });

  test('sendFile tab restores after restart', () async {
    final c = await _controller();
    c.open(TabKind.sendFile);
    final r = await _restart();
    expect(r.tabs, contains(TabKind.sendFile));
    expect(r.active, TabKind.sendFile);
  });

  test('settings is a button-only kind that restores after restart',
      () async {
    expect(TabKind.settings.movesCursor, isFalse);
    expect(TabKind.settings.name, 'settings');
    final c = await _controller();
    c.open(TabKind.settings);
    final r = await _restart();
    expect(r.active, TabKind.settings);
  });

  test('gamepad settings have defaults and persist', () async {
    final c = await _controller();
    expect(c.gamepadGyro, isFalse);
    expect(c.gamepadGyroSensitivity, TabsController.gyroSensitivityDefault);
    expect(c.gamepadGyroInvertX, isFalse);
    expect(c.gamepadGyroInvertY, isFalse);
    expect(c.gamepadHaptics, isTrue);
    expect(c.gamepadEffects, isTrue);

    var notified = 0;
    c.addListener(() => notified++);
    c
      ..setGamepadGyro(true)
      ..setGamepadGyroSensitivity(2.0)
      ..setGamepadGyroInvertX(true)
      ..setGamepadGyroInvertY(true)
      ..setGamepadHaptics(false)
      ..setGamepadEffects(false)
      ..setGamepadEffects(false); // unchanged: no notify
    expect(notified, 6);

    final r = await _restart();
    expect(r.gamepadGyro, isTrue);
    expect(r.gamepadGyroSensitivity, 2.0);
    expect(r.gamepadGyroInvertX, isTrue);
    expect(r.gamepadGyroInvertY, isTrue);
    expect(r.gamepadHaptics, isFalse);
    expect(r.gamepadEffects, isFalse);
  });

  test('corrupt or out-of-range gamepad settings fall back safely', () async {
    final c = await _controller({
      'gamepad.gyro': 'yes',
      'gamepad.haptics': 3,
      'gamepad.gyro.sensitivity': 99.0,
    });
    expect(c.gamepadGyro, isFalse);
    expect(c.gamepadHaptics, isTrue);
    expect(c.gamepadGyroSensitivity, TabsController.gyroSensitivityMax);
    c.setGamepadGyroSensitivity(-5);
    expect(c.gamepadGyroSensitivity, TabsController.gyroSensitivityMin);
  });
}
