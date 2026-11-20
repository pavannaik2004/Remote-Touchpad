import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/gesture_events.dart';
import '../services/gesture_recognizer.dart';
import '../theme.dart';

/// The Touchpad tab's body: a bordered panel that turns raw pointer events
/// into gestures (via [TouchpadGestureRecognizer]) and gestures into packets
/// passed to [send].
///
/// Owns no chrome, wakelock or connection state — `HomeShell` does. When it
/// is disposed mid-gesture (tab switch, overview opened) it releases any held
/// drag or zoom itself, because the socket stays open and the server's
/// disconnect guard never fires.
class TouchpadSurface extends StatefulWidget {
  const TouchpadSurface({
    super.key,
    required this.send,
    required this.sensitivity,
  });

  final void Function(Map<String, dynamic> packet) send;
  final double sensitivity;

  @override
  State<TouchpadSurface> createState() => _TouchpadSurfaceState();
}

class _TouchpadSurfaceState extends State<TouchpadSurface> {
  // ── Gesture recognition ──────────────────────────────────────────────────────

  late final TouchpadGestureRecognizer _recognizer;
  StreamSubscription<GestureEvent>? _gestureSub;
  Timer? _tickTimer;

  // `tick()` needs a `now` in the SAME epoch as `Contact.timestamp` (which is
  // `PointerEvent.timeStamp`, i.e. time since the Flutter engine started) —
  // the recognizer subtracts the two directly (`now - downAt`) to drive
  // long-press and three-finger-hold. A zero-based counter here would make
  // that subtraction wildly negative and silently kill both gestures (this
  // is exactly the hardware-verified bug this field exists to prevent — do
  // not reintroduce one). We track the last real pointer timestamp plus how
  // much wall-clock time has elapsed since, so `now` keeps advancing between
  // pointer events (needed so a motionless finger still reaches the
  // long-press threshold) while staying anchored to the engine's epoch.
  Duration _lastEventStamp = Duration.zero;
  final Stopwatch _sinceLastEvent = Stopwatch();

  @override
  void initState() {
    super.initState();

    _recognizer = TouchpadGestureRecognizer(sensitivity: widget.sensitivity);
    _gestureSub = _recognizer.events.listen(_onGesture);

    // Drive the recognizer's clock at 120 Hz. This both flushes accumulated
    // movement and fires the time-based transitions (long-press, 3-finger hold).
    // `now` is derived from the last real pointer timestamp plus elapsed
    // wall-clock time since — see _lastEventStamp/_sinceLastEvent above for
    // why this must NOT be a simple zero-based accumulator.
    _tickTimer = Timer.periodic(const Duration(microseconds: 8334), (_) {
      final now = _lastEventStamp + _sinceLastEvent.elapsed;
      _recognizer.tick(now);
    });
  }

  @override
  void didUpdateWidget(TouchpadSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sensitivity != oldWidget.sensitivity) {
      _recognizer.sensitivity = widget.sensitivity;
    }
  }

  // ── Command helpers ──────────────────────────────────────────────────────────

  /// Send an arbitrary JSON packet to the server.
  void _sendJson(Map<String, dynamic> packet) => widget.send(packet);

  void _click(String btn) {
    HapticFeedback.lightImpact();
    _sendJson({'type': 'click', 'button': btn.toLowerCase()});
  }

  // ── Pointer event handlers ───────────────────────────────────────────────────

  Contact _contact(PointerEvent e) => Contact(
        id: e.pointer,
        position: e.localPosition,
        timestamp: e.timeStamp,
      );

  /// Anchors [_lastEventStamp] to this event's timestamp and restarts
  /// [_sinceLastEvent] from zero, so the next timer tick's `now` resumes
  /// counting forward from a fresh, real pointer timestamp instead of
  /// drifting further from one captured events ago. Called for every pointer
  /// event — down, move, up, and cancel alike.
  void _recordEventTime(PointerEvent e) {
    _lastEventStamp = e.timeStamp;
    _sinceLastEvent
      ..reset()
      ..start();
  }

  void _onPointerDown(PointerDownEvent e) {
    _recordEventTime(e);
    // A new touch cancels any inertia still running on the server.
    _sendJson({'type': 'scroll_fling', 'vx': 0.0, 'vy': 0.0});
    _recognizer.pointerDown(_contact(e));
  }

  void _onPointerMove(PointerMoveEvent e) {
    _recordEventTime(e);
    _recognizer.pointerMove(_contact(e));
  }

  void _onPointerUp(PointerUpEvent e) {
    _recordEventTime(e);
    _recognizer.pointerUp(e.pointer, e.timeStamp);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _recordEventTime(e);
    _recognizer.cancel();
  }

  /// Translates recognizer output into protocol packets. This is the only
  /// place in the widget that knows the wire format.
  void _onGesture(GestureEvent g) {
    switch (g) {
      case MoveGesture(:final dx, :final dy):
        _sendJson({'type': 'move', 'dx': dx, 'dy': dy});
      case ScrollGesture(:final dx, :final dy):
        _sendJson({'type': 'scroll', 'dx': dx, 'dy': dy});
      case FlingGesture(:final vx, :final vy):
        _sendJson({'type': 'scroll_fling', 'vx': vx, 'vy': vy});
      case ZoomGesture(:final phase, :final scale):
        _sendJson({'type': 'zoom', 'phase': phase.name, 'scale': scale});
      case ClickGesture(:final button):
        _click(button); // existing helper — adds haptics and sends the packet
      case DragGesture(:final phase):
        if (phase == DragPhase.start) HapticFeedback.mediumImpact();
        _sendJson({'type': 'drag', 'state': phase.name});
      case SwipeGesture(:final fingers, :final direction):
        final name = _swipeAction(fingers, direction);
        if (name != null) {
          HapticFeedback.lightImpact();
          _sendJson({'type': 'action', 'name': name});
        }
    }
  }

  /// Maps a swipe to a server action name, or null if unbound.
  String? _swipeAction(int fingers, SwipeDirection d) {
    if (fingers == 3) {
      return switch (d) {
        SwipeDirection.left => 'app_prev',
        SwipeDirection.right => 'app_next',
        SwipeDirection.up => 'task_view',
        SwipeDirection.down => 'win_d',
      };
    }
    if (fingers >= 4) {
      return switch (d) {
        SwipeDirection.left => 'desktop_prev',
        SwipeDirection.right => 'desktop_next',
        SwipeDirection.up => 'volume_up',
        SwipeDirection.down => 'volume_down',
      };
    }
    return null;
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.divider, width: 1),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    // Stop listening first, then send whatever cancel() reports directly:
    // the stream is async, so its copies of these events would only arrive
    // after the subscription is gone. This releases a drag or pinch still
    // held on the PC when the tab is switched away mid-gesture.
    _gestureSub?.cancel();
    for (final e in _recognizer.cancel()) {
      _onGesture(e);
    }
    _recognizer.dispose();
    super.dispose();
  }
}
