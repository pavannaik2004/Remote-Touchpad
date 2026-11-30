import 'package:flutter/material.dart';

/// The shapes a [PadButton] can take on the Gamepad.
enum PadShape {
  /// A round face button.
  face,

  /// A wide shoulder button: a bumper or a trigger.
  shoulder,

  /// A small centre button (menu / view).
  pill,
}

/// A controller button that fires on touch *down* and reports the lift, like
/// [PressButton], but drawn as a gamepad control: pressing sinks it, fills it
/// with its [accent] and lights a glow around it.
///
/// [onUp] fires on lift **or** cancel, never on dispose — the Gamepad body
/// releases held keys itself — and a lift that arrives after the button was
/// removed (a layout switch under a held finger) is ignored.
class PadButton extends StatefulWidget {
  const PadButton({
    super.key,
    required this.label,
    required this.accent,
    required this.onDown,
    required this.onUp,
    this.shape = PadShape.face,
    this.caption,
  });

  final String label;

  /// A small second line under [label], e.g. "LT".
  final String? caption;
  final Color accent;
  final PadShape shape;
  final VoidCallback onDown;
  final VoidCallback onUp;

  @override
  State<PadButton> createState() => _PadButtonState();
}

class _PadButtonState extends State<PadButton> {
  int _fingers = 0;

  bool get _pressed => _fingers > 0;

  void _down() {
    setState(() => _fingers++);
    widget.onDown();
  }

  void _up() {
    if (!mounted || _fingers == 0) return;
    setState(() => _fingers--);
    widget.onUp();
  }

  BorderRadius get _radius => switch (widget.shape) {
        PadShape.face => BorderRadius.circular(999),
        PadShape.shoulder => const BorderRadius.vertical(
            top: Radius.circular(22),
            bottom: Radius.circular(10),
          ),
        PadShape.pill => BorderRadius.circular(999),
      };

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    final pressed = _pressed;
    final textColor = pressed ? Colors.white : accent;
    final face = widget.shape == PadShape.face;

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _down(),
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: AnimatedScale(
        scale: pressed ? 0.9 : 1,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: _radius,
            gradient: pressed
                ? RadialGradient(
                    colors: [
                      Color.lerp(accent, Colors.white, 0.25)!,
                      accent,
                      Color.lerp(accent, Colors.black, 0.35)!,
                    ],
                    stops: const [0, 0.6, 1],
                  )
                : const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF2A2A2E), Color(0xFF151517)],
                  ),
            border: Border.all(
              color: pressed ? Colors.white70 : accent.withValues(alpha: 0.55),
              width: face ? 2 : 1.5,
            ),
            boxShadow: pressed
                ? [
                    BoxShadow(
                      color: accent.withValues(alpha: 0.7),
                      blurRadius: 24,
                      spreadRadius: 2,
                    ),
                  ]
                : const [
                    BoxShadow(
                      color: Colors.black,
                      blurRadius: 6,
                      offset: Offset(0, 3),
                    ),
                  ],
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.label,
                      style: TextStyle(
                        color: textColor,
                        fontSize: face ? 26 : 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (widget.caption != null)
                      Text(
                        widget.caption!,
                        style: TextStyle(
                          color: textColor.withValues(alpha: 0.6),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
