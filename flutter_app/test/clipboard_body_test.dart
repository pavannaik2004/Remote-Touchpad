import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/clipboard_sync.dart';
import 'package:remote_touchpad/models/tab_model.dart';
import 'package:remote_touchpad/widgets/clipboard_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late TabsController tabs;
  late ClipboardHistory history;
  late List<Map<String, dynamic>> sent;
  late StreamController<Map<String, dynamic>> incoming;
  String? phoneClip;

  Future<void> setUpTabs([Map<String, Object> prefs = const {}]) async {
    SharedPreferences.setMockInitialValues(prefs);
    tabs = TabsController(await SharedPreferences.getInstance());
  }

  setUp(() async {
    sent = [];
    phoneClip = null;
    history = ClipboardHistory();
    incoming = StreamController<Map<String, dynamic>>.broadcast();
    await setUpTabs();
  });

  tearDown(() => incoming.close());

  Widget body({bool connected = true}) => MaterialApp(
        home: Scaffold(
          body: ClipboardBody(
            send: sent.add,
            connected: connected,
            messages: incoming.stream,
            tabs: tabs,
            history: history,
            readClipboard: () async => phoneClip,
            writeClipboard: (t) async => phoneClip = t,
          ),
        ),
      );

  List<Map<String, dynamic>> ofType(String type) =>
      sent.where((p) => p['type'] == type).toList();

  Future<void> receive(WidgetTester tester, Map<String, dynamic> msg) async {
    incoming.add(msg);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('watch on at mount when auto-receive is on, off at dispose',
      (tester) async {
    await tester.pumpWidget(body());
    expect(ofType('clipboard_watch'), [
      {'type': 'clipboard_watch', 'on': true},
    ]);
    await tester.pumpWidget(const SizedBox());
    expect(ofType('clipboard_watch').last,
        {'type': 'clipboard_watch', 'on': false});
  });

  testWidgets('no watch on at mount when auto-receive is off', (tester) async {
    await setUpTabs({'clipboard.auto': false});
    await tester.pumpWidget(body());
    expect(ofType('clipboard_watch'), isEmpty);
  });

  testWidgets('re-sends watch on when connected goes false → true',
      (tester) async {
    await tester.pumpWidget(body(connected: false));
    sent.clear();
    await tester.pumpWidget(body(connected: true));
    expect(ofType('clipboard_watch'), [
      {'type': 'clipboard_watch', 'on': true},
    ]);
  });

  testWidgets('switch off sends watch off and persists', (tester) async {
    await tester.pumpWidget(body());
    sent.clear();
    await tester.tap(find.byKey(const Key('clipboard.auto')));
    await tester.pump();
    expect(ofType('clipboard_watch'), [
      {'type': 'clipboard_watch', 'on': false},
    ]);
    expect(tabs.clipboardAutoReceive, isFalse);
  });

  testWidgets('Send reads the phone clipboard and sends it', (tester) async {
    phoneClip = 'hello';
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.send')));
    await tester.pump();
    expect(ofType('clipboard_set'), [
      {'type': 'clipboard_set', 'text': 'hello'},
    ]);
    expect(history.items.single.text, 'hello');
    expect(history.items.single.source, ClipSource.phone);
    expect(find.text('Sent to PC'), findsOneWidget);
  });

  testWidgets('Send cuts an oversized clipboard and says so', (tester) async {
    phoneClip = 'x' * 70000;
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.send')));
    await tester.pump();
    final text = ofType('clipboard_set').single['text'] as String;
    expect(text.length, lessThan(70000));
    expect(history.items.single.truncated, isTrue);
    expect(find.text('Sent to PC (cut to 64 KB)'), findsOneWidget);
  });

  testWidgets('Send with an empty phone clipboard sends nothing',
      (tester) async {
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.send')));
    await tester.pump();
    expect(ofType('clipboard_set'), isEmpty);
    expect(find.text('Phone clipboard is empty'), findsOneWidget);
  });

  testWidgets('Get sends clipboard_get', (tester) async {
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.get')));
    await tester.pump();
    expect(ofType('clipboard_get'), [
      {'type': 'clipboard_get'},
    ]);
  });

  testWidgets('incoming text goes to the phone clipboard and history',
      (tester) async {
    await tester.pumpWidget(body());
    await receive(
        tester, {'type': 'clipboard', 'text': 'pc', 'truncated': false});
    expect(phoneClip, 'pc');
    expect(history.items.single.source, ClipSource.pc);
    expect(find.text('Copied from PC'), findsOneWidget);
  });

  testWidgets('incoming truncated text says so', (tester) async {
    await tester.pumpWidget(body());
    await receive(
        tester, {'type': 'clipboard', 'text': 'pc', 'truncated': true});
    expect(history.items.single.truncated, isTrue);
    expect(find.text('Copied from PC (cut to 64 KB)'), findsOneWidget);
  });

  testWidgets('incoming empty text only shows a message', (tester) async {
    phoneClip = 'keep';
    await tester.pumpWidget(body());
    await receive(tester, {'type': 'clipboard', 'text': '', 'truncated': false});
    expect(phoneClip, 'keep');
    expect(history.items, isEmpty);
    expect(find.text('PC clipboard has no text'), findsOneWidget);
  });

  testWidgets('frames of other types and non-string text are ignored',
      (tester) async {
    await tester.pumpWidget(body());
    await receive(tester, {'type': 'auth_ok'});
    await receive(tester, {'type': 'clipboard', 'text': 5});
    expect(phoneClip, isNull);
    expect(history.items, isEmpty);
  });

  testWidgets('tap a history item copies it; resend sends it', (tester) async {
    history.add(const ClipItem('old', ClipSource.pc));
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.item.0')));
    await tester.pump();
    expect(phoneClip, 'old');
    expect(find.text('Copied to phone'), findsOneWidget);
    await tester.tap(find.byKey(const Key('clipboard.resend.0')));
    await tester.pump();
    expect(ofType('clipboard_set'), [
      {'type': 'clipboard_set', 'text': 'old'},
    ]);
  });

  testWidgets('buttons are disabled while disconnected', (tester) async {
    phoneClip = 'hello';
    history.add(const ClipItem('old', ClipSource.pc));
    await tester.pumpWidget(body(connected: false));
    await tester.tap(find.byKey(const Key('clipboard.send')));
    await tester.tap(find.byKey(const Key('clipboard.get')));
    await tester.tap(find.byKey(const Key('clipboard.resend.0')));
    await tester.pump();
    expect(ofType('clipboard_set'), isEmpty);
    expect(ofType('clipboard_get'), isEmpty);
  });

  testWidgets('clear empties the history', (tester) async {
    history.add(const ClipItem('old', ClipSource.pc));
    await tester.pumpWidget(body());
    await tester.tap(find.byKey(const Key('clipboard.clear')));
    await tester.pump();
    expect(history.items, isEmpty);
    expect(find.text('old'), findsNothing);
  });

  testWidgets('history survives a remount', (tester) async {
    await tester.pumpWidget(body());
    await receive(
        tester, {'type': 'clipboard', 'text': 'kept', 'truncated': false});
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(body());
    expect(find.text('kept'), findsOneWidget);
  });

  testWidgets('a frame after dispose is ignored', (tester) async {
    await tester.pumpWidget(body());
    await tester.pumpWidget(const SizedBox());
    incoming.add({'type': 'clipboard', 'text': 'late', 'truncated': false});
    await tester.pump();
    expect(phoneClip, isNull);
  });

  testWidgets('lays out in landscape', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    history.add(const ClipItem('old', ClipSource.pc));
    await tester.pumpWidget(body());
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('clipboard.send')), findsOneWidget);
  });
}
