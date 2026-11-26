import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/shortcuts_store.dart';
import 'package:remote_touchpad/widgets/shortcuts_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late List<Map<String, dynamic>> sent;
  late ShortcutsStore store;

  setUp(() async {
    sent = [];
    SharedPreferences.setMockInitialValues({});
    store = ShortcutsStore(await SharedPreferences.getInstance());
  });

  Future<void> pump(WidgetTester tester) async {
    // Tall enough that the whole grid, + Custom included, is laid out.
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ShortcutsBody(send: sent.add, store: store)),
    ));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> record(WidgetTester tester, List<String> taps,
      {String? name}) async {
    await tapKey(tester, 'shortcuts.add');
    for (final t in taps) {
      await tapKey(tester, t);
    }
    if (name != null) {
      await tester.enterText(find.byKey(const Key('custom.name')), name);
      await tester.pump();
    }
  }

  testWidgets('a preset tile sends its combo', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(sent, [
      {
        'type': 'hotkey',
        'keys': ['ctrl', 'c'],
      },
    ]);
    await tester.tap(find.text('F5'));
    await tester.pump();
    expect(sent.last, {
      'type': 'hotkey',
      'keys': ['f5'],
    });
  });

  testWidgets('recording a custom combo adds a tile that sends it',
      (tester) async {
    await pump(tester);
    await record(
        tester, ['custom.mod.ctrl', 'custom.mod.shift', 'custom.key.t']);
    await tapKey(tester, 'custom.save');
    expect(store.custom.single.keys, ['ctrl', 'shift', 't']);
    expect(find.text('Ctrl+Shift+T'), findsOneWidget);

    await tester.tap(find.text('Ctrl+Shift+T'));
    await tester.pump();
    expect(sent.last, {
      'type': 'hotkey',
      'keys': ['ctrl', 'shift', 't'],
    });
  });

  testWidgets('modifiers are ordered ctrl, shift, alt, win', (tester) async {
    await pump(tester);
    await record(tester,
        ['custom.mod.win', 'custom.mod.alt', 'custom.mod.ctrl', 'custom.key.k']);
    await tapKey(tester, 'custom.save');
    expect(store.custom.single.keys, ['ctrl', 'alt', 'win', 'k']);
  });

  testWidgets('save is disabled with only modifiers', (tester) async {
    await pump(tester);
    await record(tester, ['custom.mod.ctrl', 'custom.mod.shift']);
    final save = tester.widget<ButtonStyleButton>(
        find.byKey(const Key('custom.save')));
    expect(save.onPressed, isNull);
  });

  testWidgets('a typed name labels the tile', (tester) async {
    await pump(tester);
    await record(tester, ['custom.mod.ctrl', 'custom.key.p'], name: 'Print');
    await tapKey(tester, 'custom.save');
    expect(find.text('Print'), findsOneWidget);
    expect(store.custom.single.label, 'Print');
  });

  testWidgets('long-press a custom tile to delete it', (tester) async {
    store.add(const Shortcut('Mine', ['ctrl', 'm']));
    await pump(tester);
    await tester.longPress(find.text('Mine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Mine'), findsNothing);
    expect(store.custom, isEmpty);
    expect(sent, isEmpty);
  });
}
