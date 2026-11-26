import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/screens/tab_overview.dart';
import 'package:shared_preferences/shared_preferences.dart';

Key _card(TabKind k) => ValueKey('tab-card-${k.name}');
Key _close(TabKind k) => ValueKey('tab-close-${k.name}');
const _newTab = ValueKey('tab-new');
const _closeAll = ValueKey('tab-close-all');

void main() {
  late TabsController tabs;
  late int closed;

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: TabOverview(tabs: tabs, onClose: () => closed++),
    ));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tabs = TabsController(await SharedPreferences.getInstance());
    closed = 0;
  });

  testWidgets('shows a card per open tab', (tester) async {
    tabs.open(TabKind.airMouse);
    await pump(tester);
    expect(find.byKey(_card(TabKind.touchpad)), findsOneWidget);
    expect(find.byKey(_card(TabKind.airMouse)), findsOneWidget);
    expect(find.text('Touchpad'), findsOneWidget);
    expect(find.text('Air mouse'), findsOneWidget);
  });

  testWidgets('tapping a card selects it and closes the overview',
      (tester) async {
    tabs.open(TabKind.airMouse);
    tabs.select(TabKind.touchpad);
    await pump(tester);
    await tester.tap(find.byKey(_card(TabKind.airMouse)));
    await tester.pump();
    expect(tabs.active, TabKind.airMouse);
    expect(closed, 1);
  });

  testWidgets('× closes that tab and keeps the overview open', (tester) async {
    tabs.open(TabKind.airMouse);
    await pump(tester);
    await tester.tap(find.byKey(_close(TabKind.airMouse)));
    await tester.pump();
    expect(tabs.tabs, [TabKind.touchpad]);
    expect(find.byKey(_card(TabKind.airMouse)), findsNothing);
    expect(closed, 0);
  });

  testWidgets('New tab lists only kinds not yet open and opens the pick',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(_newTab));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('Air mouse')),
        findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Touchpad')),
        findsNothing);

    await tester.tap(find.descendant(of: sheet, matching: find.text('Air mouse')));
    await tester.pumpAndSettle();
    expect(tabs.tabs, [TabKind.touchpad, TabKind.airMouse]);
    expect(tabs.active, TabKind.airMouse);
    expect(closed, 1);
  });

  testWidgets('New tab is hidden once every kind is open', (tester) async {
    tabs.open(TabKind.airMouse);
    tabs.open(TabKind.presentation);
    await pump(tester);
    expect(find.byKey(_newTab), findsNothing);
  });

  testWidgets('Close all leaves a single touchpad and closes the overview',
      (tester) async {
    tabs.open(TabKind.airMouse);
    await pump(tester);
    await tester.tap(find.byKey(_closeAll));
    await tester.pump();
    expect(tabs.tabs, [TabKind.touchpad]);
    expect(tabs.active, TabKind.touchpad);
    expect(closed, 1);
  });
}
