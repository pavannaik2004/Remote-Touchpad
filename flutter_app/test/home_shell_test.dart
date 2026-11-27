import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/shortcuts_store.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/screens/home_shell.dart';
import 'package:remote_touchpad/services/file_sender.dart';
import 'package:remote_touchpad/services/websocket_service.dart';
import 'package:remote_touchpad/widgets/clipboard_body.dart';
import 'package:remote_touchpad/widgets/gamepad_body.dart';
import 'package:remote_touchpad/widgets/media_body.dart';
import 'package:remote_touchpad/widgets/numpad_body.dart';
import 'package:remote_touchpad/widgets/presentation_body.dart';
import 'package:remote_touchpad/widgets/send_file_body.dart';
import 'package:remote_touchpad/widgets/shortcuts_body.dart';
import 'package:remote_touchpad/widgets/touchpad_surface.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late TabsController tabs;
  late ShortcutsStore shortcuts;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tabs = TabsController(prefs);
    shortcuts = ShortcutsStore(prefs);
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    Future<List<OutgoingFile>?> Function()? pickFiles,
    Future<void> Function()? clearPicked,
  }) =>
      tester.pumpWidget(
        MaterialApp(
          home: HomeShell(
            wsService: WebSocketService(),
            serverIp: '192.168.1.10',
            tabs: tabs,
            shortcuts: shortcuts,
            pickFiles: pickFiles ?? () async => null,
            clearPicked: clearPicked ?? () async {},
          ),
        ),
      );

  OutgoingFile oneFile(String name) =>
      OutgoingFile(name: name, size: 3, open: () => Stream.value([1, 2, 3]));

  Future<void> hide(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
  }

  Future<void> show(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  // The pick button is disabled while disconnected (the shell under test
  // never connects), so tests call the body's onPick directly.
  Future<void> pick(WidgetTester tester) =>
      tester.widget<SendFileBody>(find.byType(SendFileBody)).onPick();

  // Back on the root route (or Home) only backgrounds the app on Android; the
  // shell stays mounted and the socket stays open. A body left running there
  // keeps sending — the gyro drifts the PC cursor from a pocket — so the shell
  // must drop the body while hidden, exactly as it does for the overview.
  testWidgets('backgrounding the app disposes the active tab body',
      (tester) async {
    await pumpShell(tester);
    expect(find.byType(TouchpadSurface), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(find.byType(TouchpadSurface), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(TouchpadSurface), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('opening the overview disposes the body; back closes it',
      (tester) async {
    await pumpShell(tester);
    await tester.tap(find.byTooltip('Tabs'));
    await tester.pump();
    expect(find.byType(TouchpadSurface), findsNothing);
    expect(find.text('Close all'), findsOneWidget);

    await tester.binding.handlePopRoute(); // Android back
    await tester.pump();
    expect(find.text('Close all'), findsNothing);
    expect(find.byType(TouchpadSurface), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('presentation tab builds PresentationBody', (tester) async {
    tabs.open(TabKind.presentation);
    await pumpShell(tester);
    expect(find.byType(PresentationBody), findsOneWidget);

    // Hidden → body dropped, so its dispose turns the PC's laser off.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(find.byType(PresentationBody), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('touchpad tab offers sensitivity', (tester) async {
    await pumpShell(tester);
    expect(find.byTooltip('Sensitivity'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('clipboard tab builds ClipboardBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.clipboard);
    await pumpShell(tester);
    expect(find.byType(ClipboardBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('media tab builds MediaBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.media);
    await pumpShell(tester);
    expect(find.byType(MediaBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('numpad tab builds NumpadBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.numpad);
    await pumpShell(tester);
    expect(find.byType(NumpadBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shortcuts tab builds ShortcutsBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.shortcuts);
    await pumpShell(tester);
    expect(find.byType(ShortcutsBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('gamepad tab builds GamepadBody; hiding the app drops it',
      (tester) async {
    tabs.open(TabKind.gamepad);
    await pumpShell(tester);
    expect(find.byType(GamepadBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(find.byType(GamepadBody), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('send file tab builds SendFileBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.sendFile);
    await pumpShell(tester);
    expect(find.byType(SendFileBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  // Opening the system picker hides the app, which disposes the body. The
  // picked files must still be queued when the picker returns.
  testWidgets('picker result is queued even though the body was disposed',
      (tester) async {
    tabs.open(TabKind.sendFile);
    final picked = Completer<List<OutgoingFile>?>();
    await pumpShell(tester, pickFiles: () => picked.future);
    final done = pick(tester);
    await hide(tester);
    expect(find.byType(SendFileBody), findsNothing);
    picked.complete([oneFile('photo.jpg')]);
    await done;
    await show(tester);
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget); // not connected
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('switching tabs keeps the transfer list', (tester) async {
    tabs.open(TabKind.sendFile);
    await pumpShell(tester, pickFiles: () async => [oneFile('a.pdf')]);
    await pick(tester);
    await tester.pump();
    tabs.select(TabKind.touchpad);
    await tester.pump();
    expect(find.byType(SendFileBody), findsNothing);
    tabs.select(TabKind.sendFile);
    await tester.pump();
    expect(find.text('a.pdf'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('clears picker temp files once the queue drains',
      (tester) async {
    tabs.open(TabKind.sendFile);
    var clears = 0;
    await pumpShell(
      tester,
      pickFiles: () async => [oneFile('a.pdf')],
      clearPicked: () async => clears++,
    );
    await pick(tester);
    await tester.pump();
    expect(clears, 0); // still queued
    final id = tester
        .widget<SendFileBody>(find.byType(SendFileBody))
        .sender
        .transfers
        .single
        .id;
    await tester.tap(find.byKey(Key('sendfile.cancel.$id')));
    await tester.pump();
    expect(clears, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a cancelled pick clears nothing and queues nothing',
      (tester) async {
    tabs.open(TabKind.sendFile);
    var clears = 0;
    await pumpShell(tester, clearPicked: () async => clears++);
    await pick(tester);
    await tester.pump();
    expect(find.byKey(const Key('sendfile.clear')), findsOneWidget);
    expect(clears, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
