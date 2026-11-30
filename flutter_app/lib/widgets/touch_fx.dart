import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Decorative touch feedback drawn over [child]: a glowing blob under each
/// finger, a short comet trail behind it while it moves, and a ring that
/// bursts outwards where a finger lands.
///
/// Purely visual. It only *observes* pointers (a translucent [Listener] that
/// is an ancestor of [child]), so every touch still reaches the controls
/// underneath, and the paint layer ignores pointers. Its ticker runs only while
/// something is animating — a finger resting still costs nothing.
class TouchFx extends StatefulWidget {
  const TouchFx({
    super.key,
    required this.child,
    required this.colorAt,
    this.enabled = true,
  });

  final Widget child;

  /// When false nothing is recorded or drawn. The tree keeps its shape, so
  /// toggling never remounts a control under a finger.
  final bool enabled;

  /// The accent for a finger that lands at [local] in a box of [size].
  final Color Function(Offset local, Size size) colorAt;

  static const rippleLife = 0.45; // s
  static const trailLife = 0.28; // s
  static const liftFade = 0.22; // s

  @override
  State<TouchFx> createState() => _TouchFxState();
}

class _Ripple {
  _Ripple(this.at, this.color);
  final Offset at;
  final Color color;
  double age = 0;
}

class _TrailPoint {
  _TrailPoint(this.at);
  final Offset at;
  double age = 0;
}

class _Finger {
  _Finger(this.at, this.color);
  Offset at;
  final Color color;
  final trail = <_TrailPoint>[];
  double? liftedAge; // null while the finger is down
}

class _FxModel extends ChangeNotifier {
  final ripples = <_Ripple>[];
  final fingers = <int, _Finger>{};
  final lifted = <_Finger>[];

  bool get animating =>
      ripples.isNotEmpty ||
      lifted.isNotEmpty ||
      fingers.values.any((f) => f.trail.isNotEmpty);

  void changed() => notifyListeners();
}

class _TouchFxState extends State<TouchFx> with SingleTickerProviderStateMixin {
  final _fx = _FxModel();
  Ticker? _ticker; // created on the first touch, never in dispose
  Duration _last = Duration.zero;
  Size _size = Size.zero;

  void _ensureTicking() {
    final t = _ticker ??= createTicker(_onTick);
    if (t.isActive) return;
    _last = Duration.zero;
    t.start();
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    for (final r in _fx.ripples) {
      r.age += dt;
    }
    _fx.ripples.removeWhere((r) => r.age >= TouchFx.rippleLife);
    for (final f in [..._fx.fingers.values, ..._fx.lifted]) {
      for (final p in f.trail) {
        p.age += dt;
      }
      f.trail.removeWhere((p) => p.age >= TouchFx.trailLife);
    }
    for (final f in _fx.lifted) {
      f.liftedAge = f.liftedAge! + dt;
    }
    _fx.lifted.removeWhere((f) => f.liftedAge! >= TouchFx.liftFade);
    if (!_fx.animating) _ticker?.stop();
    _fx.changed();
  }

  @override
  void didUpdateWidget(TouchFx old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) {
      _fx.ripples.clear();
      _fx.fingers.clear();
      _fx.lifted.clear();
      _ticker?.stop();
      _fx.changed();
    }
  }

  void _down(PointerDownEvent e) {
    if (!widget.enabled) return;
    final color = widget.colorAt(e.localPosition, _size);
    _fx.fingers[e.pointer] = _Finger(e.localPosition, color);
    _fx.ripples.add(_Ripple(e.localPosition, color));
    _ensureTicking();
    _fx.changed();
  }

  void _move(PointerMoveEvent e) {
    final f = _fx.fingers[e.pointer];
    if (f == null) return;
    f.trail.add(_TrailPoint(f.at));
    f.at = e.localPosition;
    _ensureTicking();
    _fx.changed();
  }

  void _end(PointerEvent e) {
    final f = _fx.fingers.remove(e.pointer);
    if (f == null) return;
    f.liftedAge = 0;
    _fx.lifted.add(f);
    _ensureTicking();
    _fx.changed();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _fx.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      _size = c.biggest;
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _end,
        onPointerCancel: _end,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(painter: _FxPainter(_fx)),
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _FxPainter extends CustomPainter {
  _FxPainter(this.fx) : super(repaint: fx);

  final _FxModel fx;

  static const _blobRadius = 30.0;

  @override
  void paint(Canvas canvas, Size size) {
    for (final r in fx.ripples) {
      final t = r.age / TouchFx.rippleLife;
      final ease = Curves.easeOutCubic.transform(t.clamp(0.0, 1.0));
      canvas.drawCircle(
        r.at,
        _blobRadius + 60 * ease,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4 * (1 - ease) + 0.5
          ..color = r.color.withValues(alpha: 0.8 * (1 - t)),
      );
    }
    for (final f in fx.lifted) {
      _paintFinger(canvas, f, 1 - f.liftedAge! / TouchFx.liftFade);
    }
    for (final f in fx.fingers.values) {
      _paintFinger(canvas, f, 1);
    }
  }

  void _paintFinger(Canvas canvas, _Finger f, double life) {
    if (life <= 0) return;
    // Comet trail: oldest point first, thin and faint; thick and bright at
    // the head.
    final pts = [...f.trail.map((p) => (p.at, p.age)), (f.at, 0.0)];
    for (var i = 1; i < pts.length; i++) {
      final k = (1 - pts[i - 1].$2 / TouchFx.trailLife).clamp(0.0, 1.0);
      if (k <= 0) continue;
      canvas.drawLine(
        pts[i - 1].$1,
        pts[i].$1,
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = _blobRadius * 1.6 * k
          ..color = f.color.withValues(alpha: 0.45 * k * life)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }
    final grow = 1 + (1 - life) * 0.4;
    canvas.drawCircle(
      f.at,
      _blobRadius * 1.5 * grow,
      Paint()
        ..color = f.color.withValues(alpha: 0.35 * life)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    canvas.drawCircle(
      f.at,
      _blobRadius * grow,
      Paint()..color = Colors.white.withValues(alpha: 0.22 * life),
    );
    canvas.drawCircle(
      f.at,
      _blobRadius * grow,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white.withValues(alpha: 0.75 * life),
    );
  }

  @override
  bool shouldRepaint(_FxPainter old) => old.fx != fx;
}
