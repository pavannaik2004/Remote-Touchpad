import 'dart:ui' show Offset;

/// One finger on the touch surface at one instant.
///
/// The recognizer consumes contacts rather than Flutter pointer events so it
/// stays free of UI dependencies — and so the same normalised stream could
/// feed an HID report encoder if the Bluetooth path is ever revisited.
class Contact {
  const Contact({
    required this.id,
    required this.position,
    required this.timestamp,
  });

  final int id;
  final Offset position;

  /// Monotonic time from `PointerEvent.timeStamp`. Never `DateTime.now()` —
  /// injected time is what makes the recognizer deterministically testable.
  final Duration timestamp;
}

/// Base type for everything the recognizer emits.
sealed class GestureEvent {
  const GestureEvent();
}

/// Relative cursor movement, in already-scaled pixels.
class MoveGesture extends GestureEvent {
  const MoveGesture(this.dx, this.dy);
  final double dx;
  final double dy;
}

/// Scroll delta in 1/120-notch units. +dy scrolls the view up, +dx right.
class ScrollGesture extends GestureEvent {
  const ScrollGesture(this.dx, this.dy);
  final double dx;
  final double dy;
}

/// Scroll inertia handed to the server, which decays it. (0, 0) cancels.
class FlingGesture extends GestureEvent {
  const FlingGesture(this.vx, this.vy);
  final double vx;
  final double vy;
}

enum ZoomPhase { start, update, end }

/// Pinch. [scale] is a per-tick ratio (distance now / distance last tick),
/// so a dropped packet cannot cause drift. It is 1.0 for start and end.
class ZoomGesture extends GestureEvent {
  const ZoomGesture(this.phase, this.scale);
  final ZoomPhase phase;
  final double scale;
}

/// [button] is 'left', 'right' or 'double'.
class ClickGesture extends GestureEvent {
  const ClickGesture(this.button);
  final String button;
}

enum DragPhase { start, end }

class DragGesture extends GestureEvent {
  const DragGesture(this.phase);
  final DragPhase phase;
}

enum SwipeDirection { left, right, up, down }

/// A multi-finger swipe. Fires once per touch session.
class SwipeGesture extends GestureEvent {
  const SwipeGesture(this.fingers, this.direction);
  final int fingers;
  final SwipeDirection direction;
}
