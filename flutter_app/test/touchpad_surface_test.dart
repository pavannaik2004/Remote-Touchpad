import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/widgets/touchpad_surface.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  // Switching tabs (or opening the overview) disposes the surface while the
  // socket stays open, so the server's disconnect guard never fires. The
  // surface itself must release a held drag, or the PC's button stays down.
  testWidgets('disposing mid-drag sends drag end', (tester) async {
    final sent = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      _app(TouchpadSurface(send: sent.add, sensitivity: 1.0)),
    );
    final c = tester.getCenter(find.byType(TouchpadSurface));

    // Tap, then press again inside kDoubleTapDragMs → drag on the 2nd down.
    final g = await tester.createGesture();
    await g.down(c, timeStamp: const Duration(milliseconds: 1000));
    await g.up(timeStamp: const Duration(milliseconds: 1060));
    await g.down(c, timeStamp: const Duration(milliseconds: 1100));
    await tester.pump();
    expect(sent, contains(equals({'type': 'drag', 'state': 'start'})));
    expect(sent.where((p) => p['type'] == 'drag'), hasLength(1)); // no end yet

    await tester.pumpWidget(_app(const SizedBox())); // dispose the surface
    expect(sent.last, {'type': 'drag', 'state': 'end'});
    await g.cancel();
  });

  testWidgets('a sensitivity change reaches the recognizer', (tester) async {
    final sent = <Map<String, dynamic>>[];
    final key = GlobalKey();
    await tester.pumpWidget(
      _app(TouchpadSurface(key: key, send: sent.add, sensitivity: 1.0)),
    );
    await tester.pumpWidget(
      _app(TouchpadSurface(key: key, send: sent.add, sensitivity: 2.0)),
    );
    final c = tester.getCenter(find.byType(TouchpadSurface));

    final g = await tester.createGesture();
    await g.down(c, timeStamp: const Duration(milliseconds: 1000));
    await g.moveBy(const Offset(5, 0),
        timeStamp: const Duration(milliseconds: 1010));
    await tester.pump(const Duration(milliseconds: 20)); // let the tick flush

    final moves = sent.where((p) => p['type'] == 'move').toList();
    expect(moves.last['dx'], 10.0); // 5 px × 2.0
    await g.up(timeStamp: const Duration(milliseconds: 1030));
    await tester.pumpWidget(_app(const SizedBox()));
  });
}
