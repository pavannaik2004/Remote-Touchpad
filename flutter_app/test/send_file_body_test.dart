import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/file_sender.dart';
import 'package:remote_touchpad/widgets/send_file_body.dart';

class _Rig {
  _Rig() {
    var n = 0;
    sender = FileSender(
      send: sent.add,
      messages: messages.stream,
      connection: connection.stream,
      connected: true,
      newId: () => 'f${++n}',
    );
  }

  final sent = <Map<String, dynamic>>[];
  final messages = StreamController<Map<String, dynamic>>.broadcast();
  final connection = StreamController<bool>.broadcast();
  late final FileSender sender;
  int picks = 0;

  Widget body({bool connected = true}) => MaterialApp(
        home: Scaffold(
          body: SendFileBody(
            sender: sender,
            connected: connected,
            onPick: () async => picks++,
          ),
        ),
      );

  Future<void> reply(WidgetTester tester, Map<String, dynamic> msg) async {
    messages.add(msg);
    await tester.pump();
  }
}

OutgoingFile _bytes(String name, List<int> data) =>
    OutgoingFile(name: name, size: data.length, open: () => Stream.value(data));

Finder _row(String id) => find.byKey(Key('sendfile.item.$id'));

Finder _inRow(String id, String text) =>
    find.descendant(of: _row(id), matching: find.text(text));

void main() {
  testWidgets('pick button calls onPick and is disabled while disconnected',
      (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.body());
    await tester.tap(find.byKey(const Key('sendfile.pick')));
    expect(rig.picks, 1);

    await tester.pumpWidget(rig.body(connected: false));
    await tester.tap(find.byKey(const Key('sendfile.pick')));
    expect(rig.picks, 1);
  });

  testWidgets('empty state says where files land', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.body());
    expect(find.textContaining(r'Downloads\RemoteTouchpad'), findsOneWidget);
  });

  testWidgets('rows show each state', (tester) async {
    final rig = _Rig();
    final src = StreamController<List<int>>();
    await tester.pumpWidget(rig.body());
    rig.sender.enqueue([
      _bytes('a.jpg', [1]),
      OutgoingFile(name: 'b.bin', size: 100000, open: () => src.stream),
      _bytes('c.txt', [3]),
    ]);
    await tester.pump();
    expect(_inRow('f2', 'Waiting'), findsOneWidget);
    expect(_inRow('f3', 'Waiting'), findsOneWidget);

    await rig.reply(tester, {'type': 'file_ack', 'id': 'f1', 'seq': 0});
    expect(_inRow('f1', 'Saving…'), findsOneWidget);

    await rig.reply(tester,
        {'type': 'file_saved', 'id': 'f1', 'name': 'a (1).jpg', 'path': 'p'});
    expect(_inRow('f1', 'Saved on PC as a (1).jpg'), findsOneWidget);

    src.add(List.filled(fileChunkSize, 0));
    await tester.pump();
    await rig.reply(tester, {'type': 'file_ack', 'id': 'f2', 'seq': 0});
    expect(_inRow('f2', '32.0 KB of 97.7 KB'), findsOneWidget);
    expect(
        find.descendant(
            of: _row('f2'), matching: find.byType(LinearProgressIndicator)),
        findsOneWidget);

    await rig.reply(
        tester, {'type': 'file_error', 'id': 'f2', 'reason': 'no_space'});
    expect(_inRow('f2', 'Not enough space on the PC'), findsOneWidget);

    rig.sender.cancel('f3');
    await tester.pump();
    expect(_inRow('f3', 'Cancelled'), findsOneWidget);
  });

  testWidgets('× cancels; finished rows have no ×', (tester) async {
    final rig = _Rig();
    final src = StreamController<List<int>>();
    await tester.pumpWidget(rig.body());
    rig.sender.enqueue([
      _bytes('a.jpg', [1]),
      OutgoingFile(name: 'b.bin', size: 100, open: () => src.stream),
    ]);
    await tester.pump();
    await rig.reply(tester, {'type': 'file_ack', 'id': 'f1', 'seq': 0});
    await rig.reply(tester,
        {'type': 'file_saved', 'id': 'f1', 'name': 'a.jpg', 'path': 'p'});
    expect(find.byKey(const Key('sendfile.cancel.f1')), findsNothing);

    await tester.tap(find.byKey(const Key('sendfile.cancel.f2')));
    await tester.pump();
    expect(rig.sent.last, {'type': 'file_cancel', 'id': 'f2'});
    expect(_inRow('f2', 'Cancelled'), findsOneWidget);
    expect(find.byKey(const Key('sendfile.cancel.f2')), findsNothing);
  });

  testWidgets('Clear finished removes only finished rows', (tester) async {
    final rig = _Rig();
    final src = StreamController<List<int>>();
    await tester.pumpWidget(rig.body());
    rig.sender.enqueue([
      _bytes('a.jpg', [1]),
      OutgoingFile(name: 'b.bin', size: 100, open: () => src.stream),
    ]);
    await tester.pump();
    await rig.reply(tester, {'type': 'file_ack', 'id': 'f1', 'seq': 0});
    await rig.reply(tester,
        {'type': 'file_saved', 'id': 'f1', 'name': 'a.jpg', 'path': 'p'});
    await tester.tap(find.byKey(const Key('sendfile.clear')));
    await tester.pump();
    expect(_row('f1'), findsNothing);
    expect(_row('f2'), findsOneWidget);
  });
}
