import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/widgets/settings_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late TabsController tabs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tabs = TabsController(await SharedPreferences.getInstance());
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SettingsBody(tabs: tabs))),
    );
  }

  testWidgets('one sensitivity slider per pointer tab', (tester) async {
    await pump(tester);
    for (final kind in TabKind.values) {
      expect(
        find.byKey(Key('settings.sensitivity.${kind.name}')),
        kind.movesCursor ? findsOneWidget : findsNothing,
        reason: kind.name,
      );
    }
  });

  testWidgets('dragging a slider changes that tab\'s sensitivity',
      (tester) async {
    await pump(tester);
    final before = tabs.sensitivity(TabKind.touchpad);
    final slider = find.descendant(
      of: find.byKey(const Key('settings.sensitivity.touchpad')),
      matching: find.byType(Slider),
    );
    await tester.drag(slider, const Offset(200, 0));
    await tester.pump();
    expect(tabs.sensitivity(TabKind.touchpad), greaterThan(before));
    expect(tabs.sensitivity(TabKind.airMouse),
        TabKind.airMouse.defaultSensitivity);
  });

  testWidgets('switches write the controller and reflect it', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('settings.gamepad.gyro')));
    await tester.tap(find.byKey(const Key('settings.gamepad.haptics')));
    await tester.tap(find.byKey(const Key('settings.laser')));
    await tester.tap(find.byKey(const Key('settings.clipboardAuto')));
    await tester.pump();
    expect(tabs.gamepadGyro, isTrue);
    expect(tabs.gamepadHaptics, isFalse);
    expect(tabs.laserOn, isFalse);
    expect(tabs.clipboardAutoReceive, isFalse);

    tabs.setGamepadGyro(false);
    await tester.pump();
    final tile = tester.widget<SwitchListTile>(find.descendant(
      of: find.byKey(const Key('settings.gamepad.gyro')),
      matching: find.byType(SwitchListTile),
    ));
    expect(tile.value, isFalse);
  });

  testWidgets('layout segment sets the gamepad layout', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('settings.gamepad.layout.wasd')));
    await tester.pump();
    expect(tabs.gamepadLayout, GamepadLayout.wasd);
  });
}
