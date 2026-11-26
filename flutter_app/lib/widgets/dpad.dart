import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/key_names.dart';
import '../theme.dart';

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
            child: Container(
              decoration: BoxDecoration(
                color: AppTheme.card,
                shape: BoxShape.circle,
                border: Border.all(color: AppTheme.divider),
              ),
              child: Stack(
                children: [
                  _label(widget.up, Alignment.topCenter),
                  _label(widget.down, Alignment.bottomCenter),
                  _label(widget.left, Alignment.centerLeft),
                  _label(widget.right, Alignment.centerRight),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _label(String key, Alignment at) => Align(
        alignment: at,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            keyLabel(key),
            style: TextStyle(
              color: _active.contains(key) ? Colors.blueAccent : Colors.white70,
              fontSize: 28,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
}
