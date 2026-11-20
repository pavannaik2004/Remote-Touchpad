import 'dart:async';
import 'dart:ui' show Offset;

import 'gesture_events.dart';

// ── Timing and distance constants ────────────────────────────────────────────
// Ported verbatim from the pre-refactor touchpad_screen.dart.

/// A press shorter than this, with little drift, is a tap.
const int kTapMaxMs = 250;

/// Drift past this many pixels turns a tap into a move.
const double kTapMoveThreshold = 12.0;

/// One finger held still this long begins a drag.
const int kLongPressMs = 500;

/// Pressing again within this long after a tap lifts begins a drag at once.
const int kDoubleTapDragMs = 300;

/// Centroid travel that locks a two-finger session into scrolling.
const double kScrollThreshold = 10.0;

/// Change in mean contact spread that locks a two-finger session into zoom.
const double kZoomThreshold = 16.0;

/// Finger pixels → 1/120-notch scroll units.
const double kScrollScale = 1.5;

/// Multiplier turning the last scroll delta into fling velocity.
const double kFlingBoost = 5.0;

/// A two-finger press shorter than this, without movement, is a right click.
const int kTwoFingerTapMaxMs = 350;

/// A lift only flings if the last meaningful scroll delta happened within
/// this many ms — otherwise the fingers had already stopped moving.
const int kFlingMaxAgeMs = 80;

/// Centroid travel that triggers a multi-finger swipe.
const double kSwipeThreshold = 22.0;

/// Three fingers still down this long without swiping become a drag.
const int kThreeHoldMs = 300;

/// What the current touch session has been resolved to.
enum _Mode {
  idle, point, drag, twoUndecided, scroll, zoom, spent,
  multiUndecided, swipe, drag3,
}

/// Recognises trackpad gestures from a stream of [Contact]s.
///
/// Pure Dart: no widgets, no timers, no wall-clock reads. Time arrives via
/// [Contact.timestamp] and [tick], which is what makes behaviour testable.
class TouchpadGestureRecognizer {
  TouchpadGestureRecognizer({this.sensitivity = 1.5});

  /// Multiplies raw finger deltas before they become cursor movement.
  double sensitivity;

  final _controller = StreamController<GestureEvent>.broadcast();
  Stream<GestureEvent> get events => _controller.stream;

  final Map<int, Offset> _positions = {};
  int get _fingers => _positions.length;

  _Mode _mode = _Mode.idle;

  // Pending cursor movement, flushed by tick().
  double _pendingDx = 0.0;
  double _pendingDy = 0.0;

  // Single-finger tap / long-press state.
  Duration? _downAt;
  Offset? _downPos;
  Duration? _lastTapLiftAt;

  // ── Two-finger session state ───────────────────────────────────────────────
  Duration? _twoDownAt;
  Offset _twoStartCentroid = Offset.zero;
  double _twoStartSpread = 0.0;
  Offset _lastCentroid = Offset.zero;
  double _lastSpread = 0.0;
  double _lastScrollDx = 0.0;
  double _lastScrollDy = 0.0;
  Duration? _lastScrollAt;

  // ── Three/four-finger session state ────────────────────────────────────────
  int _multiFingers = 0;
  Duration? _multiDownAt;
  Offset _multiStartCentroid = Offset.zero;

  Offset get _centroid {
    if (_positions.isEmpty) return Offset.zero;
    var sum = Offset.zero;
    for (final p in _positions.values) {
      sum += p;
    }
    return sum / _positions.length.toDouble();
  }

  /// Mean distance from the centroid — the pinch measure.
  double get _spread {
    if (_positions.length < 2) return 0.0;
    final c = _centroid;
    var total = 0.0;
    for (final p in _positions.values) {
      total += (p - c).distance;
    }
    return total / _positions.length;
  }

  void _emit(GestureEvent e) => _controller.add(e);

  // ── Input ──────────────────────────────────────────────────────────────────

  void pointerDown(Contact c) {
    _positions[c.id] = c.position;

    // A session already ended this glass-touch; keep bookkeeping correct
    // (so the final lift still clears to idle) but start nothing new until
    // every finger has lifted.
    if (_mode == _Mode.spent) return;

    // A new finger landing while the current session has already RESOLVED
    // — and so may have already emitted a START event (drag, scroll, zoom,
    // swipe, drag3) — must not silently reinterpret the touch as a new
    // gesture. Doing so would overwrite _mode with no matching END ever
    // emitted for the one that just got clobbered (e.g. a left button that
    // stays held on the server). Finish the resolved session cleanly
    // instead, which also freezes the glass (mode -> spent) until every
    // finger lifts. Unresolved modes (idle, point, twoUndecided,
    // multiUndecided) have emitted nothing yet, so it is safe to keep
    // (re)initialising them below for the new finger count.
    if (_mode == _Mode.drag ||
        _mode == _Mode.scroll ||
        _mode == _Mode.zoom ||
        _mode == _Mode.swipe ||
        _mode == _Mode.drag3) {
      _finishResolvedSession(c.timestamp);
      return;
    }

    if (_fingers == 1) {
      _downAt = c.timestamp;
      _downPos = c.position;

      final lift = _lastTapLiftAt;
      if (lift != null &&
          (c.timestamp - lift).inMilliseconds < kDoubleTapDragMs) {
        // Tap-then-hold: begin the drag immediately, no long-press wait.
        _lastTapLiftAt = null;
        _mode = _Mode.drag;
        _emit(const DragGesture(DragPhase.start));
      } else {
        _lastTapLiftAt = null;
        _mode = _Mode.point;
      }
    } else if (_fingers == 2) {
      _mode = _Mode.twoUndecided;
      _twoDownAt = c.timestamp;
      _twoStartCentroid = _centroid;
      _twoStartSpread = _spread;
      _lastCentroid = _twoStartCentroid;
      _lastSpread = _twoStartSpread;
      _lastScrollDx = 0.0;
      _lastScrollDy = 0.0;
      _lastScrollAt = null;
      // Any pending single-finger movement or tap is void now.
      _pendingDx = 0.0;
      _pendingDy = 0.0;
      _downPos = null;
    } else if (_fingers >= 3) {
      if (_mode == _Mode.multiUndecided) {
        // A finger added before the gesture resolved — e.g. a staggered
        // 4-finger landing. Update the finger count and re-baseline the
        // centroid so the swipe direction/threshold reflect all fingers
        // now down, but keep the original down-time so the hold-to-drag
        // timer stays honest across the staggered landing.
        _multiFingers = _fingers;
        _multiStartCentroid = _centroid;
        _lastCentroid = _multiStartCentroid;
      } else {
        _mode = _Mode.multiUndecided;
        _multiFingers = _fingers;
        _multiDownAt = c.timestamp;
        _multiStartCentroid = _centroid;
        _lastCentroid = _multiStartCentroid;
      }
      _pendingDx = 0.0;
      _pendingDy = 0.0;
      _downPos = null;
    }
  }

  void pointerMove(Contact c) {
    if (_mode == _Mode.spent) return;

    final prev = _positions[c.id];
    if (prev == null) return;
    _positions[c.id] = c.position;

    if (_fingers >= 3) {
      _handleMultiFingerMove();
      return;
    }
    if (_fingers == 2) {
      _handleTwoFingerMove(c.timestamp);
      return;
    }
    if (_fingers != 1) return;

    final down = _downPos;
    if (down != null && (c.position - down).distance > kTapMoveThreshold) {
      // Drifted too far to still be a tap or a pending long-press.
      _downPos = null;
    }

    final dx = (c.position.dx - prev.dx) * sensitivity;
    final dy = (c.position.dy - prev.dy) * sensitivity;
    // Accumulate every delta, however small — tick()'s threshold (below) is
    // the single filter that decides when accumulated movement is worth
    // flushing. Gating here too would silently drop slow, deliberate motion.
    _pendingDx += dx;
    _pendingDy += dy;
  }

  void _handleTwoFingerMove(Duration now) {
    final centroid = _centroid;
    final spread = _spread;

    if (_mode == _Mode.twoUndecided) {
      final travel = (centroid - _twoStartCentroid).distance;
      final spreadChange = (spread - _twoStartSpread).abs();

      final scrollScore = travel / kScrollThreshold;
      final zoomScore = spreadChange / kZoomThreshold;

      if (scrollScore < 1.0 && zoomScore < 1.0) return; // still undecided

      // First threshold crossed wins; a tie goes to the larger overshoot.
      if (zoomScore > scrollScore) {
        _mode = _Mode.zoom;
        _lastSpread = spread;
        _emit(const ZoomGesture(ZoomPhase.start, 1.0));
      } else {
        _mode = _Mode.scroll;
        _lastCentroid = centroid;
      }
      return;
    }

    if (_mode == _Mode.scroll) {
      final dy = (centroid.dy - _lastCentroid.dy) * kScrollScale;
      // Content follows the finger: swiping right moves content right, which
      // is a leftward view scroll, so dx is negated.
      final dx = -(centroid.dx - _lastCentroid.dx) * kScrollScale;
      _lastCentroid = centroid;
      // Emit every centroid delta, however small — the server accumulates
      // sub-notch scroll units, so gating here only discards slow scrolling.
      _lastScrollDx = dx;
      _lastScrollDy = dy;
      _lastScrollAt = now;
      _emit(ScrollGesture(dx, dy));
    } else if (_mode == _Mode.zoom) {
      if (_lastSpread <= 0.0 || spread <= 0.0) return;
      final ratio = spread / _lastSpread;
      _lastSpread = spread;
      if ((ratio - 1.0).abs() > 0.001) {
        _emit(ZoomGesture(ZoomPhase.update, ratio));
      }
    }
  }

  void _handleMultiFingerMove() {
    final centroid = _centroid;

    if (_mode == _Mode.multiUndecided) {
      final delta = centroid - _multiStartCentroid;
      if (delta.distance <= kSwipeThreshold) return;

      _mode = _Mode.swipe;
      final horizontal = delta.dx.abs() > delta.dy.abs();
      final direction = horizontal
          ? (delta.dx > 0 ? SwipeDirection.right : SwipeDirection.left)
          : (delta.dy > 0 ? SwipeDirection.down : SwipeDirection.up);
      _emit(SwipeGesture(_multiFingers, direction));
      return;
    }

    if (_mode == _Mode.drag3) {
      final dx = (centroid.dx - _lastCentroid.dx) * sensitivity;
      final dy = (centroid.dy - _lastCentroid.dy) * sensitivity;
      _lastCentroid = centroid;
      // Accumulate every delta; tick()'s threshold is the single filter.
      _pendingDx += dx;
      _pendingDy += dy;
    }
    // _Mode.swipe: already fired for this session; ignore further movement.
  }

  void pointerUp(int id, Duration now) {
    _positions.remove(id);
    final m = _mode;

    if (m == _Mode.twoUndecided || m == _Mode.scroll || m == _Mode.zoom) {
      _finishTwoFingerSession(now);
    } else if (m == _Mode.multiUndecided ||
        m == _Mode.swipe ||
        m == _Mode.drag3) {
      _finishMultiFingerSession();
    } else if (m == _Mode.drag) {
      if (_positions.isEmpty) {
        _endDrag();
        _reset();
      }
    } else if (m == _Mode.point) {
      if (_positions.isEmpty) _finishTap(now);
    } else if (m == _Mode.spent) {
      if (_positions.isEmpty) _reset();
    }
  }

  void _endDrag() {
    _emit(const DragGesture(DragPhase.end));
    _lastTapLiftAt = null; // a drag ending is not a tap
  }

  void _finishTap(Duration now) {
    final downAt = _downAt;
    if (downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds < kTapMaxMs) {
      _lastTapLiftAt = now;
      _emit(const ClickGesture('left'));
    }
    _reset();
  }

  void _finishTwoFingerSession(Duration now) {
    if (_mode == _Mode.scroll) {
      // Amplify the last delta into a fling; the server decays it. Only if
      // that delta is recent — a pause before lift means the fingers had
      // already stopped moving, and no pointerMove fires while still, so a
      // stale delta here would otherwise fling motion that never happened.
      final at = _lastScrollAt;
      if (at != null && (now - at).inMilliseconds <= kFlingMaxAgeMs) {
        _emit(FlingGesture(
          _lastScrollDx * kFlingBoost,
          _lastScrollDy * kFlingBoost,
        ));
      }
    } else if (_mode == _Mode.zoom) {
      _emit(const ZoomGesture(ZoomPhase.end, 1.0));
    } else if (_mode == _Mode.twoUndecided) {
      final downAt = _twoDownAt;
      if (downAt != null &&
          (now - downAt).inMilliseconds < kTwoFingerTapMaxMs) {
        _emit(const ClickGesture('right'));
      }
    }
    _twoDownAt = null;
    _lastScrollDx = 0.0;
    _lastScrollDy = 0.0;
    _lastScrollAt = null;
    _downAt = null;
    _downPos = null;
    _mode = _positions.isEmpty ? _Mode.idle : _Mode.spent;
  }

  void _finishMultiFingerSession() {
    if (_mode == _Mode.drag3) _emit(const DragGesture(DragPhase.end));
    _multiFingers = 0;
    _multiDownAt = null;
    _pendingDx = 0.0;
    _pendingDy = 0.0;
    _downAt = null;
    _downPos = null;
    _mode = _positions.isEmpty ? _Mode.idle : _Mode.spent;
  }

  /// A new finger landed on top of an already-RESOLVED session (one that
  /// may have already emitted a START event). Ends it cleanly — with
  /// whatever END event it owes — rather than letting `pointerDown`
  /// silently reinterpret the touch and orphan that START. Reuses the
  /// existing two-finger/multi-finger finishers, which already set
  /// `_mode` to `spent` (since `_positions` is never empty here — the new
  /// finger is still down) and clear the relevant session state.
  void _finishResolvedSession(Duration now) {
    if (_mode == _Mode.drag) {
      _endDrag();
      _downAt = null;
      _downPos = null;
      _pendingDx = 0.0;
      _pendingDy = 0.0;
      _mode = _Mode.spent;
    } else if (_mode == _Mode.scroll || _mode == _Mode.zoom) {
      _finishTwoFingerSession(now);
    } else if (_mode == _Mode.swipe || _mode == _Mode.drag3) {
      _finishMultiFingerSession();
    }
  }

  /// A pointer was cancelled by the system — abandon the session cleanly.
  ///
  /// Returns, in order, the end events it emitted (empty when nothing was
  /// held). [events] is async, so a caller that is tearing down and cancels
  /// its subscription right after this call would never see them on the
  /// stream — it must send these itself, or the PC keeps the button / Ctrl.
  List<GestureEvent> cancel() {
    final ended = <GestureEvent>[
      if (_mode == _Mode.drag) const DragGesture(DragPhase.end),
      if (_mode == _Mode.zoom) const ZoomGesture(ZoomPhase.end, 1.0),
      if (_mode == _Mode.drag3) const DragGesture(DragPhase.end),
    ];
    ended.forEach(_emit);
    _positions.clear();
    _reset();
    return ended;
  }

  // ── Clock ──────────────────────────────────────────────────────────────────

  /// Called at the UI's flush rate. Emits accumulated movement and fires
  /// time-based transitions such as long-press.
  void tick(Duration now) {
    final downAt = _downAt;
    if (_mode == _Mode.point &&
        _fingers == 1 &&
        downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds >= kLongPressMs) {
      _mode = _Mode.drag;
      _emit(const DragGesture(DragPhase.start));
    }

    final multiDownAt = _multiDownAt;
    if (_mode == _Mode.multiUndecided &&
        _multiFingers == 3 &&
        multiDownAt != null &&
        (now - multiDownAt).inMilliseconds >= kThreeHoldMs) {
      _mode = _Mode.drag3;
      _lastCentroid = _centroid;
      _emit(const DragGesture(DragPhase.start));
    }

    if (_pendingDx.abs() > 0.05 || _pendingDy.abs() > 0.05) {
      _emit(MoveGesture(
        double.parse(_pendingDx.toStringAsFixed(2)),
        double.parse(_pendingDy.toStringAsFixed(2)),
      ));
      _pendingDx = 0.0;
      _pendingDy = 0.0;
    }
  }

  void _reset() {
    _mode = _Mode.idle;
    _downAt = null;
    _downPos = null;
    _pendingDx = 0.0;
    _pendingDy = 0.0;
  }

  void dispose() => _controller.close();
}
