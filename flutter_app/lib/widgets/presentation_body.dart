import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/tab_model.dart';
import '../theme.dart';
import 'touchpad_surface.dart';

/// The Presentation tab: the ordinary touchpad on top (it moves the cursor,
/// and so the PC's laser dot), slide controls below.
///
/// Owns the laser's lifecycle on the phone side. The PC shows the dot only
/// while this body is mounted with the laser preference on:
///  * mount → `laser on` (if the preference is on);
///  * reconnect (`connected` false → true) → `laser on` again, because the
///    server's `release_all` turned it off when the old socket dropped;
///  * dispose → `laser off`. That covers tab switch, the ▦ overview and the
///    app being hidden — all of which the shell handles by dropping the body.
///    On ⏏ the socket closes first and this packet is dropped; the server's
///    disconnect guard turns the dot off instead.
class PresentationBody extends StatefulWidget {
  const PresentationBody({
    super.key,
    required this.send,
    required this.sensitivity,
    required this.connected,
    required this.tabs,
  });

  final void Function(Map<String, dynamic> packet) send;
  final double sensitivity;
  final bool connected;
  final TabsController tabs;

  @override
  State<PresentationBody> createState() => _PresentationBodyState();
}

class _PresentationBodyState extends State<PresentationBody> {
  late bool _laserOn;

  @override
  void initState() {
    super.initState();
    _laserOn = widget.tabs.laserOn;
    if (_laserOn) _sendLaser(true);
  }

  @override
  void didUpdateWidget(PresentationBody old) {
    super.didUpdateWidget(old);
    if (!old.connected && widget.connected && _laserOn) _sendLaser(true);
  }

  @override
  void dispose() {
    _sendLaser(false);
    super.dispose();
  }

  void _sendLaser(bool on) => widget.send({'type': 'laser', 'on': on});

  void _present(String action) =>
      widget.send({'type': 'present', 'action': action});

  void _toggleLaser() {
    HapticFeedback.selectionClick();
    setState(() => _laserOn = !_laserOn);
    widget.tabs.setLaserOn(_laserOn);
    _sendLaser(_laserOn);
  }

  @override
  Widget build(BuildContext context) {
    final surface = TouchpadSurface(
      send: widget.send,
      sensitivity: widget.sensitivity,
    );
    return OrientationBuilder(
      builder: (context, orientation) {
        if (orientation == Orientation.landscape) {
          return Row(
            children: [
              Expanded(child: surface),
              SizedBox(width: 240, child: _controls(vertical: true)),
            ],
          );
        }
        return Column(
          children: [
            Expanded(flex: 55, child: surface),
            Expanded(flex: 45, child: _controls(vertical: false)),
          ],
        );
      },
    );
  }

  Widget _controls({required bool vertical}) {
    final small = Row(
      children: [
        _small('start', Icons.play_arrow, 'Start'),
        _small('black', Icons.stop, 'Black'),
        _small('end', Icons.close, 'Esc'),
        Expanded(
          child: _PressButton(
            key: const Key('present.laser'),
            onDown: _toggleLaser,
            color: _laserOn ? Colors.redAccent : AppTheme.card,
            child: _label(Icons.radio_button_checked, 'Laser',
                color: _laserOn ? Colors.white : Colors.white54),
          ),
        ),
      ],
    );
    final prev = _big('prev', Icons.chevron_left, 'PREV');
    final next = _big('next', Icons.chevron_right, 'NEXT');
    return Container(
      color: AppTheme.surface,
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          SizedBox(height: 56, child: small),
          const SizedBox(height: 8),
          Expanded(
            child: vertical
                ? Column(children: [prev, const SizedBox(height: 8), next])
                : Row(children: [prev, const SizedBox(width: 8), next]),
          ),
        ],
      ),
    );
  }

  Widget _small(String action, IconData icon, String label) => Expanded(
        child: _PressButton(
          key: Key('present.$action'),
          onDown: () {
            HapticFeedback.selectionClick();
            _present(action);
          },
          color: AppTheme.card,
          child: _label(icon, label),
        ),
      );

  Widget _big(String action, IconData icon, String label) => Expanded(
        child: _PressButton(
          key: Key('present.$action'),
          onDown: () {
            HapticFeedback.mediumImpact();
            _present(action);
          },
          color: AppTheme.card,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: Colors.white),
              Text(label,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.5)),
            ],
          ),
        ),
      );

  Widget _label(IconData icon, String text, {Color color = Colors.white70}) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: color),
          Text(text, style: TextStyle(color: color, fontSize: 11)),
        ],
      );
}

/// A button that fires on touch *down*, so a slide changes the instant the
/// finger lands, with no tap-recognizer delay. It shows a pressed state.
class _PressButton extends StatefulWidget {
  const _PressButton({
    super.key,
    required this.onDown,
    required this.color,
    required this.child,
  });

  final VoidCallback onDown;
  final Color color;
  final Widget child;

  @override
  State<_PressButton> createState() => _PressButtonState();
}

class _PressButtonState extends State<_PressButton> {
  bool _pressed = false;

  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) {
          _set(true);
          widget.onDown();
        },
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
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
