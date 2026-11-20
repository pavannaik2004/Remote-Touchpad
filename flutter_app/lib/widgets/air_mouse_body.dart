import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/gyro_service.dart';

/// The Air-mouse tab's body: tilting the phone moves the cursor (gyroscope),
/// with left/right click pads and a scroll strip between them.
///
/// The gyro runs only while this widget is mounted — `HomeShell` builds just
/// the active tab, so switching away (or opening the overview) stops it.
class AirMouseBody extends StatefulWidget {
  const AirMouseBody({
    super.key,
    required this.send,
    required this.sensitivity,
  });

  final void Function(Map<String, dynamic> packet) send;
  final double sensitivity;

  @override
  State<AirMouseBody> createState() => _AirMouseBodyState();
}

class _AirMouseBodyState extends State<AirMouseBody> {
  final _gyro = GyroService();
  StreamSubscription<(int, int)>? _gyroSub;

  @override
  void initState() {
    super.initState();
    _gyro.sensitivity = widget.sensitivity;
    _gyro.start();
    _gyroSub = _gyro.deltas.listen((delta) {
      final (dx, dy) = delta;
      widget.send({
        'type': 'move',
        'dx': dx.toDouble(),
        'dy': dy.toDouble(),
      });
    });
  }

  @override
  void didUpdateWidget(AirMouseBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _gyro.sensitivity = widget.sensitivity;
  }

  void _click(String btn) {
    HapticFeedback.lightImpact();
    widget.send({'type': 'click', 'button': btn.toLowerCase()});
  }

  @override
  Widget build(BuildContext context) {
    // Gyro axes depend on how the phone is held.
    _gyro.isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return Row(
      children: [
        Expanded(
          child: _ClickPad(
            onTap: () => _click('LEFT'),
            margin: const EdgeInsets.fromLTRB(16, 24, 4, 24),
            borderColor: Colors.blue.withValues(alpha: 0.5),
            icon: Icons.mouse,
            color: Colors.blue,
            label: 'LEFT\nCLICK',
          ),
        ),
        _ScrollStrip(
          onScroll: (v) => widget.send({'type': 'scroll', 'dx': 0.0, 'dy': v}),
          onFling: (v) =>
              widget.send({'type': 'scroll_fling', 'vx': 0.0, 'vy': v}),
        ),
        Expanded(
          child: _ClickPad(
            onTap: () => _click('RIGHT'),
            margin: const EdgeInsets.fromLTRB(4, 24, 16, 24),
            borderColor: Colors.white24,
            icon: Icons.ads_click,
            color: Colors.white54,
            label: 'RIGHT\nCLICK',
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _gyroSub?.cancel();
    _gyro.dispose();
    super.dispose();
  }
}

class _ClickPad extends StatelessWidget {
  const _ClickPad({
    required this.onTap,
    required this.margin,
    required this.borderColor,
    required this.icon,
    required this.color,
    required this.label,
  });

  final VoidCallback onTap;
  final EdgeInsets margin;
  final Color borderColor;
  final IconData icon;
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: margin,
        decoration: BoxDecoration(
          color: Colors.transparent,
          border: Border.all(color: borderColor, width: 1.5),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 32),
              const SizedBox(height: 8),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.2,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Thin vertical touchpad strip between L/R click buttons.
/// Swipe up = scroll up, swipe down = scroll down (natural feel).
/// Scroll delta is sent as float; fling inertia is handled by the server.
class _ScrollStrip extends StatelessWidget {
  const _ScrollStrip({required this.onScroll, required this.onFling});
  final void Function(double value) onScroll;
  final void Function(double velocity) onFling;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onVerticalDragUpdate: (d) {
        final delta = d.delta.dy * 1.5;
        if (delta.abs() > 0.1) onScroll(delta);
      },
      onVerticalDragEnd: (d) {
        // Convert pixels/s → per-tick velocity (60 Hz), 3x multiplier for strong fling
        final velocity = d.velocity.pixelsPerSecond.dy * 3.0 / 60.0;
        onFling(velocity);
      },
      child: Container(
        width: 30,
        margin: const EdgeInsets.symmetric(vertical: 32),
        decoration: BoxDecoration(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Center(
          child: Icon(Icons.swap_vert, color: Colors.white24, size: 18),
        ),
      ),
    );
  }
}
