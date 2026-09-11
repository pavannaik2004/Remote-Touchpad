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

/// What the current touch session has been resolved to.
enum _Mode { idle, point, drag }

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

  void _emit(GestureEvent e) => _controller.add(e);

  // ── Input ──────────────────────────────────────────────────────────────────

  void pointerDown(Contact c) {
    _positions[c.id] = c.position;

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
    }
  }

  void pointerMove(Contact c) {
    final prev = _positions[c.id];
    if (prev == null) return;
    _positions[c.id] = c.position;

    if (_fingers != 1) return;

    final down = _downPos;
    if (down != null && (c.position - down).distance > kTapMoveThreshold) {
      // Drifted too far to still be a tap or a pending long-press.
      _downPos = null;
    }

    final dx = (c.position.dx - prev.dx) * sensitivity;
    final dy = (c.position.dy - prev.dy) * sensitivity;
    if (dx.abs() > 0.1 || dy.abs() > 0.1) {
      _pendingDx += dx;
      _pendingDy += dy;
    }
  }

  void pointerUp(int id, Duration now) {
    final wasOne = _fingers == 1;
    _positions.remove(id);
    if (_fingers != 0 || !wasOne) return;

    if (_mode == _Mode.drag) {
      _emit(const DragGesture(DragPhase.end));
      _lastTapLiftAt = null; // a drag ending is not a tap
      _reset();
      return;
    }

    final downAt = _downAt;
    if (downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds < kTapMaxMs) {
      _lastTapLiftAt = now;
      _emit(const ClickGesture('left'));
    }
    _reset();
  }

  /// A pointer was cancelled by the system — abandon the session cleanly.
  void cancel() {
    if (_mode == _Mode.drag) _emit(const DragGesture(DragPhase.end));
    _positions.clear();
    _reset();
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
