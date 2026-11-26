import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart';

/// A button that fires on touch *down*, so the PC reacts the instant the
/// finger lands, with no tap-recognizer delay. It shows a pressed state.
///
/// * [onUp] fires when the finger lifts **or** the pointer is cancelled —
///   never on dispose: a body that holds keys releases them itself.
/// * With [repeat], [onDown] fires again after 400 ms, then every 100 ms,
///   until up, cancel or dispose (e.g. volume, ⌫). The repeat is phone-side:
///   synthetic keys don't auto-repeat on the PC.
class PressButton extends StatefulWidget {
  const PressButton({
    super.key,
    required this.onDown,
    this.onUp,
    this.repeat = false,
    required this.color,
    required this.child,
  });

  final VoidCallback onDown;
  final VoidCallback? onUp;
  final bool repeat;
  final Color color;
  final Widget child;

  static const repeatDelay = Duration(milliseconds: 400);
  static const repeatEvery = Duration(milliseconds: 100);

  @override
  State<PressButton> createState() => _PressButtonState();
}

class _PressButtonState extends State<PressButton> {
  bool _pressed = false;
  Timer? _repeat;

  /// Stops the repeat the moment the app is hidden. The shell drops the body
  /// on hide, but on a device that rebuild can't happen (frames are off by
  /// then), so the repeat would keep sending from the background.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _stopRepeat);
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
  }

  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  void _down() {
    _set(true);
    widget.onDown();
    if (widget.repeat) {
      _repeat?.cancel();
      _repeat = Timer(PressButton.repeatDelay, () {
        widget.onDown();
        _repeat = Timer.periodic(PressButton.repeatEvery, (_) => widget.onDown());
      });
    }
  }

  void _up() {
    // A finger already down keeps routing to this Listener after the button
    // is removed (e.g. the Gamepad switched layout). The owner released the
    // key itself on removal, so a late lift is ignored.
    if (!mounted) return;
    _repeat?.cancel();
    _repeat = null;
    _set(false);
    widget.onUp?.call();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _repeat?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _down(),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 80),
          decoration: BoxDecoration(
            color: _pressed
                ? Color.lerp(widget.color, Colors.white, 0.15)
                : widget.color,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.divider),
          ),
          // Scale labels down rather than overflow on small screens or
          // with a large system font size.
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: widget.child),
          ),
        ),
      ),
    );
  }
}
