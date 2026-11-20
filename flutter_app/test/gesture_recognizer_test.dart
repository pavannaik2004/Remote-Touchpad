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

  test('two fingers translating together lock into scroll', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    // Move both down by well past the scroll threshold.
    h.move(1, 100, 200 + kScrollThreshold + 10);
    h.move(2, 140, 200 + kScrollThreshold + 10);
    await h.advance(16);

    final s = h.of<ScrollGesture>();
    expect(s, isNotEmpty);
    expect(s.last.dy, greaterThan(0)); // swipe down scrolls the view up
    expect(h.of<ZoomGesture>(), isEmpty);
  });

  /// Two fingers at x=100 and x=300, spread symmetrically about their midpoint.
  ///
  /// Steps must be small: `pointerMove` delivers one finger at a time, so a
  /// large first step drifts the centroid past `kScrollThreshold` and the
  /// session locks into SCROLL before the spread is ever evaluated. At 6px per
  /// finger the intermediate centroid drift is 3px, well under the threshold.
  Future<void> pinch(Harness h, double step, int steps) async {
    var left = 100.0;
    var right = 300.0;
    for (var i = 0; i < steps; i++) {
      left -= step;
      right += step;
      h.move(1, left, 200);
      h.move(2, right, 200);
      await h.advance(16);
    }
  }

  test('two fingers spreading apart lock into zoom', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5);

    final z = h.of<ZoomGesture>();
    expect(z.first.phase, ZoomPhase.start);
    expect(z.last.scale, greaterThan(1.0)); // spreading zooms in
    expect(h.of<ScrollGesture>(), isEmpty);
  });

  test('pinching in emits a scale below 1', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, -6, 5);

    expect(h.of<ZoomGesture>().last.scale, lessThan(1.0));
  });

  test('a locked scroll never becomes a zoom', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);   // lock into scroll
    h.move(2, 140, 260);
    await h.advance(16);
    h.move(1, 40, 260);    // now spread far apart
    h.move(2, 240, 260);
    await h.advance(16);

    expect(h.of<ZoomGesture>(), isEmpty);
  });

  test('lifting from a scroll emits a fling', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<FlingGesture>().single.vy, greaterThan(0));
  });

  test('lifting from a zoom emits the end phase', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<ZoomGesture>().last.phase, ZoomPhase.end);
  });

  test('a quick two-finger tap emits a right click', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    await h.advance(100);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<ClickGesture>().single.button, 'right');
  });

  test('lifting from a scroll after a long pause does not fling', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16); // scroll locked and emitted here

    // Fingers stop moving and sit still — no pointerMove fires during a
    // pause, so this only advances time.
    await h.advance(kFlingMaxAgeMs + 20);

    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<FlingGesture>(), isEmpty);
  });

  test('a new finger touching down during spent does not start a new '
      'session, but the glass still clears', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16); // locked into scroll

    final scrollCountBefore = h.of<ScrollGesture>().length;
    expect(scrollCountBefore, greaterThan(0));

    h.up(1); // one finger lifts; the other is still down -> mode is spent

    // A new finger touches down while spent, and both remaining fingers move
    // well past both thresholds. Nothing new should be recognised.
    h.down(3, 300, 200);
    h.move(2, 140, 400);
    h.move(3, 300, 400);
    await h.advance(16);

    expect(h.of<ScrollGesture>().length, scrollCountBefore);
    expect(h.of<ZoomGesture>(), isEmpty);

    h.up(2);
    h.up(3);
    await h.advance(0);

    // Now that the glass is fully clear, a fresh two-finger gesture must
    // work normally again.
    h.down(4, 100, 200);
    h.down(5, 140, 200);
    h.move(4, 100, 260);
    h.move(5, 140, 260);
    await h.advance(16);

    expect(h.of<ScrollGesture>().length, greaterThan(scrollCountBefore));
  });

  /// Puts [n] fingers down in a row at y=200.
  void putDown(Harness h, int n) {
    for (var i = 0; i < n; i++) {
      h.down(i + 1, 100.0 + i * 40, 200);
    }
  }

  /// Moves [n] fingers by the same offset.
  void shift(Harness h, int n, double dx, double dy) {
    for (var i = 0; i < n; i++) {
      h.move(i + 1, 100.0 + i * 40 + dx, 200 + dy);
    }
  }

  test('three fingers swiping up opens task view', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, 0, -(kSwipeThreshold + 10));
    await h.advance(16);

    final s = h.of<SwipeGesture>().single;
    expect(s.fingers, 3);
    expect(s.direction, SwipeDirection.up);
  });

  test('three-finger swipe fires only once per session', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, 0, -(kSwipeThreshold + 10));
    await h.advance(16);
    shift(h, 3, 0, -(kSwipeThreshold * 4));
    await h.advance(16);

    expect(h.of<SwipeGesture>().length, 1);
  });

  test('three fingers swiping right switches to the next app', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, kSwipeThreshold + 10, 0);
    await h.advance(16);

    expect(h.of<SwipeGesture>().single.direction, SwipeDirection.right);
  });

  test('three fingers held still then moved becomes a drag', () async {
    final h = Harness();
    putDown(h, 3);
    await h.advance(kThreeHoldMs + 20);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);

    shift(h, 3, 20, 0);
    await h.advance(16);
    expect(h.of<MoveGesture>(), isNotEmpty);

    h.up(1);
    await h.advance(0);
    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });

  test('four fingers swiping right switches virtual desktop', () async {
    final h = Harness();
    putDown(h, 4);
    shift(h, 4, kSwipeThreshold + 10, 0);
    await h.advance(16);

    final s = h.of<SwipeGesture>().single;
    expect(s.fingers, 4);
    expect(s.direction, SwipeDirection.right);
  });

  test('four fingers swiping up is a distinct vertical gesture', () async {
    final h = Harness();
    putDown(h, 4);
    shift(h, 4, 0, -(kSwipeThreshold + 10));
    await h.advance(16);

    expect(h.of<SwipeGesture>().single.direction, SwipeDirection.up);
  });

  test('an incidental third finger that taps and lifts during an active '
      'scroll supersedes it instead of resuming the scroll afterwards',
      () async {
    // Covers the tap-and-lift case: the palm never overlaps the real
    // fingers' continued movement. The lingering-palm case, where the palm
    // stays down while the real fingers keep moving, is covered separately
    // below ('a lingering palm during an active scroll ...').
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16); // locked into scroll

    final scrollCountBefore = h.of<ScrollGesture>().length;
    expect(scrollCountBefore, greaterThan(0));

    // A third (palm) finger touches down while the original two are still
    // down and mid-scroll, then lifts again without ever moving. The
    // touch-down itself cleanly finishes the resolved scroll session
    // (marking it spent) rather than reinterpreting the touch as a new
    // multi-finger gesture.
    h.down(3, 300, 200);
    h.up(3);
    await h.advance(0);

    // The original two fingers are still down and keep moving. If the
    // session had resumed as a scroll, this would emit more ScrollGesture
    // events; instead it stays spent until the whole glass clears.
    h.move(1, 100, 400);
    h.move(2, 140, 400);
    await h.advance(16);

    expect(h.of<ScrollGesture>().length, scrollCountBefore);
    expect(h.of<SwipeGesture>(), isEmpty);
    expect(h.of<DragGesture>(), isEmpty);

    h.up(1);
    h.up(2);
    await h.advance(0);

    // Glass is fully clear again; a fresh two-finger gesture works normally.
    h.down(4, 100, 200);
    h.down(5, 140, 200);
    h.move(4, 100, 260);
    h.move(5, 140, 260);
    await h.advance(16);

    expect(h.of<ScrollGesture>().length, greaterThan(scrollCountBefore));
  });

  test('a lingering palm during an active scroll does not let the real '
      'fingers fire a spurious swipe', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16); // locked into scroll

    final scrollCountBefore = h.of<ScrollGesture>().length;
    expect(scrollCountBefore, greaterThan(0));

    // A third (palm) finger lands and stays down — it does not lift —
    // while the original two fingers keep moving well past kSwipeThreshold.
    // Under the old behaviour this routed their motion through a 3-point
    // centroid in _handleMultiFingerMove, which could itself cross
    // kSwipeThreshold and fire a spurious swipe mid-scroll. The fix ends
    // the scroll cleanly (mode -> spent) right when the palm lands, so the
    // real fingers' subsequent moves are ignored outright.
    h.down(3, 300, 200);
    h.move(1, 100, 260 + kSwipeThreshold + 20);
    h.move(2, 140, 260 + kSwipeThreshold + 20);
    await h.advance(16);

    expect(h.of<SwipeGesture>(), isEmpty);
    expect(h.of<ScrollGesture>().length, scrollCountBefore);
  });

  test('a 4th finger landing during an active three-finger drag ends it '
      'with exactly one start and one end', () async {
    final h = Harness();
    putDown(h, 3);
    await h.advance(kThreeHoldMs + 20); // promotes to drag3

    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.start).length,
      1,
    );

    h.down(4, 100.0 + 3 * 40, 200); // 4th finger lands mid-drag
    await h.advance(0);

    h.up(1);
    h.up(2);
    h.up(3);
    h.up(4);
    await h.advance(0);

    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.start).length,
      1,
    );
    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.end).length,
      1,
    );
  });

  test('a 2nd finger landing during an active one-finger drag ends it with '
      'exactly one start and one end', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20); // promotes to drag

    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.start).length,
      1,
    );

    h.down(2, 140, 100); // 2nd finger lands mid-drag
    await h.advance(0);

    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.start).length,
      1,
    );
    expect(
      h.of<DragGesture>().where((d) => d.phase == DragPhase.end).length,
      1,
    );
  });

  test('a 3rd finger landing during an active zoom ends it with '
      'ZoomPhase.end', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5); // locks into zoom

    expect(h.of<ZoomGesture>().first.phase, ZoomPhase.start);

    h.down(3, 500, 200); // 3rd finger lands mid-zoom
    await h.advance(0);

    expect(h.of<ZoomGesture>().last.phase, ZoomPhase.end);
  });

  test('a staggered 4-finger landing swipes with the correct finger count',
      () async {
    final h = Harness();
    putDown(h, 3); // 3 fingers down, no movement yet
    h.down(4, 100.0 + 3 * 40, 200); // 4th lands before any threshold crossing
    shift(h, 4, kSwipeThreshold + 10, 0);
    await h.advance(16);

    final s = h.of<SwipeGesture>().single;
    expect(s.fingers, 4);
  });

  test('a 4th finger landing after a 3-finger swipe already resolved does '
      'not fire a second swipe', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, kSwipeThreshold + 10, 0); // resolves into a 3-finger swipe
    await h.advance(16);

    expect(h.of<SwipeGesture>().length, 1);
    expect(h.of<SwipeGesture>().single.fingers, 3);

    h.down(4, 100.0 + 3 * 40, 200); // 4th finger lands after the swipe fired
    await h.advance(0);

    // Further movement of all 4 fingers must not fire a second swipe.
    shift(h, 4, kSwipeThreshold * 4, 0);
    await h.advance(16);

    expect(h.of<SwipeGesture>().length, 1);
  });

  test(
      'long-press requires tick()\'s now and Contact.timestamp to share one '
      'epoch', () async {
    // Reproduces the production bug this branch fixes: touchpad_screen.dart
    // fed pointerDown/pointerMove real PointerEvent.timeStamp values (time
    // since the Flutter engine started — already large by the time a user
    // touches the screen) while driving tick() from a Duration that started
    // at Duration.zero when the widget was built. `now - downAt` was then a
    // large NEGATIVE duration that never crossed kLongPressMs, so
    // long-press-to-drag silently never fired on real hardware, even after
    // holding a finger still for seconds.
    //
    // Unlike Harness (which drives Contact.timestamp and tick() off one
    // shared counter, hiding this class of bug by construction), this test
    // deliberately feeds them from two unrelated epochs to pin the
    // recognizer's half of the contract: it trusts that both inputs share
    // an epoch and does not — and must not — try to reconcile a mismatch
    // itself, which would only hide this class of caller bug rather than
    // surface it.
    final recognizer = TouchpadGestureRecognizer();
    final events = <GestureEvent>[];
    recognizer.events.listen(events.add);

    // A Contact timestamp drawn from a large, "engine uptime"-style epoch.
    recognizer.pointerDown(
      Contact(
        id: 1,
        position: Offset.zero,
        timestamp: const Duration(seconds: 500),
      ),
    );

    // tick() driven from an unrelated epoch that starts at zero — well past
    // kLongPressMs in ITS OWN terms, but nowhere near contact epoch's
    // 500-second base.
    recognizer.tick(const Duration(milliseconds: kLongPressMs + 200));
    await Future<void>.delayed(Duration.zero);

    expect(
      events.whereType<DragGesture>(),
      isEmpty,
      reason: 'mismatched epochs must not let now - downAt cross the '
          'long-press threshold',
    );

    recognizer.dispose();
  });

  // A widget tearing down mid-gesture cancels its subscription right after
  // calling cancel(); the stream is async, so the end events must also come
  // back synchronously or the PC is left holding the button / Ctrl.
  test('cancel returns the end events synchronously', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20); // drag started
    final ended = h.recognizer.cancel();
    expect(ended, hasLength(1));
    expect((ended.single as DragGesture).phase, DragPhase.end);
  });

  test('cancel mid-zoom returns the zoom end', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5);
    final ended = h.recognizer.cancel();
    expect((ended.single as ZoomGesture).phase, ZoomPhase.end);
  });

  test('cancel with nothing held returns nothing', () {
    expect(Harness().recognizer.cancel(), isEmpty);
  });
}
