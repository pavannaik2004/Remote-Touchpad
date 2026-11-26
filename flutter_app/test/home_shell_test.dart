import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/screens/home_shell.dart';
import 'package:remote_touchpad/services/websocket_service.dart';
import 'package:remote_touchpad/widgets/media_body.dart';
import 'package:remote_touchpad/widgets/presentation_body.dart';
import 'package:remote_touchpad/widgets/touchpad_surface.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late TabsController tabs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tabs = TabsController(await SharedPreferences.getInstance());
  });

  Future<void> pumpShell(WidgetTester tester) => tester.pumpWidget(
        MaterialApp(
          home: HomeShell(
            wsService: WebSocketService(),
            serverIp: '192.168.1.10',
            tabs: tabs,
          ),
        ),
      );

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

  testWidgets('media tab builds MediaBody and hides sensitivity',
      (tester) async {
    tabs.open(TabKind.media);
    await pumpShell(tester);
    expect(find.byType(MediaBody), findsOneWidget);
    expect(find.byTooltip('Sensitivity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
