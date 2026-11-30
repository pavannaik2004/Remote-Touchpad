import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/key_names.dart';

/// The keys an 8-way pad holds for a finger at [fromCentre] (screen
/// coordinates, y pointing down) on a pad of [radius].
///
/// Inside the dead zone (under 30% of the radius) nothing is held. Outside it
/// the circle is cut into eight 45° sectors centred on the axes and the
/// diagonals; a diagonal holds two keys. A finger that slides past the edge
/// keeps its direction.
Set<String> dpadDirections(
  Offset fromCentre,
  double radius, {
  required String up,
  required String down,
  required String left,
  required String right,
}) {
  if (fromCentre.distance < 0.3 * radius) return {};
  final angle = math.atan2(-fromCentre.dy, fromCentre.dx); // y up
  final sector = (angle / (math.pi / 4)).round() % 8;
  return switch (sector) {
    0 => {right},
    1 => {up, right},
    2 => {up},
    3 => {up, left},
    4 => {left},
    5 => {down, left},
    6 => {down},
    _ => {down, right},
  };
}

/// An 8-way directional pad. It follows its first finger: sliding to another
/// direction releases the keys that are no longer under it and presses the
/// new ones. Lifting or cancelling releases everything. Dispose makes no
/// callbacks — the Gamepad body releases held keys itself.
class DPad extends StatefulWidget {
  const DPad({
    super.key,
    required this.up,
    required this.down,
    required this.left,
    required this.right,
    required this.onDown,
    required this.onUp,
  });

  final String up;
  final String down;
  final String left;
  final String right;
  final void Function(String key) onDown;
  final void Function(String key) onUp;

  /// Fill colour of a held arm.
  static const accent = Color(0xFF8B5CF6);

  @override
  State<DPad> createState() => _DPadState();
}

class _DPadState extends State<DPad> {
  int? _pointer;
  Set<String> _active = {};

  void _update(Offset local, Size size) {
    final next = dpadDirections(
      local - size.center(Offset.zero),
      size.shortestSide / 2,
      up: widget.up,
      down: widget.down,
      left: widget.left,
      right: widget.right,
    );
    _apply(next);
  }

  void _apply(Set<String> next) {
    for (final k in _active.difference(next)) {
      widget.onUp(k);
    }
    for (final k in next.difference(_active)) {
      widget.onDown(k);
    }
    if (!setEquals(next, _active)) setState(() => _active = next);
  }

  void _end(PointerEvent e) {
    // A finger already down keeps routing here after the pad is removed;
    // the owner released its keys on removal, so a late lift is ignored.
    if (!mounted || e.pointer != _pointer) return;
    _pointer = null;
    _apply({});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          _pointer = e.pointer;
          _update(e.localPosition, size);
        },
        onPointerMove: (e) {
          if (mounted && e.pointer == _pointer) _update(e.localPosition, size);
        },
        onPointerUp: _end,
        onPointerCancel: _end,
        child: Center(
          child: AspectRatio(
            aspectRatio: 1,
            child: LayoutBuilder(builder: (context, box) {
              final side = box.biggest.shortestSide;
              return TweenAnimationBuilder<Offset>(
                tween: Tween(end: _tilt()),
                duration: const Duration(milliseconds: 90),
                curve: Curves.easeOut,
                builder: (context, tilt, child) => Transform(
                  alignment: Alignment.center,
                  // Rock the pad into the screen on the pressed side.
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, 0.0018)
                    ..rotateX(tilt.dy * 0.22)
                    ..rotateY(-tilt.dx * 0.22),
                  child: child,
                ),
                child: CustomPaint(
                  painter: _CrossPainter(
                    up: _active.contains(widget.up),
                    down: _active.contains(widget.down),
                    left: _active.contains(widget.left),
                    right: _active.contains(widget.right),
                    accent: DPad.accent,
                  ),
                  child: Stack(
                    children: [
                      _label(widget.up, Alignment.topCenter, side),
                      _label(widget.down, Alignment.bottomCenter, side),
                      _label(widget.left, Alignment.centerLeft, side),
                      _label(widget.right, Alignment.centerRight, side),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      );
    });
  }

  /// Unit-ish vector toward the held direction, screen y down.
  Offset _tilt() {
    var x = 0.0, y = 0.0;
    if (_active.contains(widget.up)) y -= 1;
    if (_active.contains(widget.down)) y += 1;
    if (_active.contains(widget.left)) x -= 1;
    if (_active.contains(widget.right)) x += 1;
    final v = Offset(x, y);
    return v.distance > 1 ? v / v.distance : v;
  }

  Widget _label(String key, Alignment at, double side) => Align(
        alignment: at,
        child: SizedBox(
          width: side * _CrossPainter.arm,
          height: side * _CrossPainter.arm,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                keyLabel(key),
                style: TextStyle(
                  color: _active.contains(key) ? Colors.white : Colors.white54,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      );
}

/// A cross-shaped rocker. Held arms fill with [accent] and glow.
class _CrossPainter extends CustomPainter {
  _CrossPainter({
    required this.up,
    required this.down,
    required this.left,
    required this.right,
    required this.accent,
  });

  /// Arm width as a fraction of the pad's side.
  static const arm = 0.34;

  final bool up, down, left, right;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final w = s * arm;
    final r = Radius.circular(w * 0.22);
    final vertical = RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: w, height: s), r);
    final horizontal = RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: s, height: w), r);
    final cross = Path.combine(PathOperation.union,
        Path()..addRRect(vertical), Path()..addRRect(horizontal));

    // Drop shadow, body, rim.
    canvas.drawPath(
      cross.shift(Offset(0, s * 0.025)),
      Paint()
        ..color = Colors.black
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.03),
    );
    canvas.drawPath(
      cross,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF2C2C31), Color(0xFF141416)],
        ).createShader(Rect.fromCircle(center: c, radius: s / 2)),
    );
    canvas.drawPath(
      cross,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white12,
    );

    // Held arms.
    final half = w / 2;
    final arms = <Rect>[
      if (up) Rect.fromLTRB(c.dx - half, c.dy - s / 2, c.dx + half, c.dy - half),
      if (down) Rect.fromLTRB(c.dx - half, c.dy + half, c.dx + half, c.dy + s / 2),
      if (left) Rect.fromLTRB(c.dx - s / 2, c.dy - half, c.dx - half, c.dy + half),
      if (right) Rect.fromLTRB(c.dx + half, c.dy - half, c.dx + s / 2, c.dy + half),
    ];
    for (final a in arms) {
      final rr = RRect.fromRectAndRadius(a, r);
      canvas.drawRRect(
        rr.inflate(s * 0.02),
        Paint()
          ..color = accent.withValues(alpha: 0.55)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.05),
      );
      canvas.drawRRect(
        rr,
        Paint()
          ..shader = RadialGradient(
            colors: [Color.lerp(accent, Colors.white, 0.3)!, accent],
          ).createShader(a),
      );
    }

    // Centre dimple.
    canvas.drawCircle(
      c,
      w * 0.28,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF0A0A0B), Color(0xFF1E1E22)],
        ).createShader(Rect.fromCircle(center: c, radius: w * 0.28)),
    );
  }

  @override
  bool shouldRepaint(_CrossPainter old) =>
      old.up != up ||
      old.down != down ||
      old.left != left ||
      old.right != right ||
      old.accent != accent;
}
