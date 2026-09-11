import 'dart:ui' show Offset;

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/gesture_events.dart';
import 'package:remote_touchpad/services/gesture_recognizer.dart';

/// Collects everything the recognizer emits so tests can assert on it.
class Harness {
  Harness({double sensitivity = 1.0})
      : recognizer = TouchpadGestureRecognizer(sensitivity: sensitivity) {
    recognizer.events.listen(events.add);
  }

  final TouchpadGestureRecognizer recognizer;
  final List<GestureEvent> events = [];

  Duration _now = Duration.zero;

  void down(int id, double x, double y) => recognizer.pointerDown(
        Contact(id: id, position: Offset(x, y), timestamp: _now),
      );

  void move(int id, double x, double y) => recognizer.pointerMove(
        Contact(id: id, position: Offset(x, y), timestamp: _now),
      );

  void up(int id) => recognizer.pointerUp(id, _now);

  /// Advance time and let the recognizer act on it.
  Future<void> advance(int ms) async {
    _now += Duration(milliseconds: ms);
    recognizer.tick(_now);
    await Future<void>.delayed(Duration.zero); // let the stream drain
  }

  List<T> of<T>() => events.whereType<T>().toList();
}

void main() {
  test('quick tap emits a left click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>().single.button, 'left');
  });

  test('slow tap does not click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kTapMaxMs + 50);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>(), isEmpty);
  });

  test('tap that drifts past the move threshold does not click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    h.move(1, 100 + kTapMoveThreshold + 5, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>(), isEmpty);
  });

  test('one finger moving emits accumulated movement on tick', () async {
    final h = Harness(sensitivity: 2.0);
    h.down(1, 100, 100);
    h.move(1, 105, 110);
    await h.advance(16);

    final m = h.of<MoveGesture>().single;
    expect(m.dx, 10.0); // 5px * 2.0 sensitivity
    expect(m.dy, 20.0);
  });

  test('holding one finger past the long-press window starts a drag', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);

    h.up(1);
    await h.advance(0);
    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });

  test('tap then press within the window starts a drag immediately', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(50); // well inside kDoubleTapDragMs
    h.down(1, 100, 100);
    await h.advance(0);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);
  });

  test('cancel ends an active drag', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20);
    h.recognizer.cancel();
    await h.advance(0);

    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });
}
