import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/gyro_service.dart';
import '../services/websocket_service.dart';
import '../theme.dart';
import '../widgets/keyboard_panel.dart';
import 'connect_screen.dart';

class GyroScreen extends StatefulWidget {
  const GyroScreen({super.key, required this.wsService});

  final WebSocketService wsService;

  @override
  State<GyroScreen> createState() => _GyroScreenState();
}

class _GyroScreenState extends State<GyroScreen> {
  final _gyro = GyroService();
  StreamSubscription<(int, int)>? _gyroSub;

  bool _showKeyboard = false;
  bool _connected = false;
  StreamSubscription<bool>? _connSub;

  @override
  void initState() {
    super.initState();
    _connected = widget.wsService.isConnected;
    _connSub = widget.wsService.connectionState.listen((s) {
      if (mounted) setState(() => _connected = s);
    });
    _gyro.start();
    _gyroSub = _gyro.deltas.listen((delta) {
      final (dx, dy) = delta;
      widget.wsService.sendJson({
        'type': 'move',
        'dx': dx.toDouble(),
        'dy': dy.toDouble(),
      });
    });
    WakelockPlus.enable();
  }

  void _sendJson(Map<String, dynamic> p) => widget.wsService.sendJson(p);

  void _disconnect() {
    widget.wsService.disconnect();
    Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute(builder: (_) => const ConnectScreen()));
  }

  void _showSensitivitySheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _GyroSensSheet(
        value: _gyro.sensitivity,
        onChanged: (v) => setState(() => _gyro.sensitivity = v),
      ),
    );
  }

  void _click(String btn) {
    HapticFeedback.lightImpact();
    _sendJson({'type': 'click', 'button': btn.toLowerCase()});
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {    // Update gyro orientation whenever the widget rebuilds with a new orientation
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    _gyro.isLandscape = isLandscape;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            // ── Main content ───────────────────────────────────────────────────
            Positioned.fill(
              child: Column(
                children: [
                  // Top bar: status + sensitivity
                  _buildTopBar(context),

                  // Click buttons
                  Expanded(child: _buildClickArea()),

                  // Bottom toolbar
                  _buildBottomToolbar(),
                ],
              ),
            ),

            // Keyboard panel
            if (_showKeyboard)
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => setState(() => _showKeyboard = false),
                  child: Container(color: Colors.transparent),
                ),
              ),
            KeyboardPanel(
              visible: _showKeyboard,
              onClose: () => setState(() => _showKeyboard = false),
              onSendKey: (text) => _sendJson({'type': 'key', 'text': text}),
              onEnter: () => _sendJson({'type': 'action', 'name': 'enter'}),
              onBackspace: () =>
                  _sendJson({'type': 'action', 'name': 'backspace'}),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      color: AppTheme.toolbar,
      child: Row(
        children: [
          // Connection dot
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: _connected ? Colors.blue : Colors.redAccent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          const Text(
            'Gyro Mode',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.tune, size: 20, color: Colors.white54),
            tooltip: 'Sensitivity',
            onPressed: () => _showSensitivitySheet(context),
          ),
        ],
      ),
    );
  }

  Widget _buildClickArea() {
    return Row(
      children: [
        // Left click
        Expanded(
          child: GestureDetector(
            onTap: () => _click('LEFT'),
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 24, 4, 24),
              decoration: BoxDecoration(
                color: Colors.transparent,
                border: Border.all(
                  color: Colors.blue.withValues(alpha: 0.5),
                  width: 1.5,
                ),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.mouse, color: Colors.blue, size: 32),
                    SizedBox(height: 8),
                    Text(
                      'LEFT\nCLICK',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.blue,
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
          ),
        ),

        // Center scroll strip
        _ScrollStrip(
          onScroll: (v) => _sendJson({'type': 'scroll', 'dx': 0.0, 'dy': v}),
          onFling: (v) => _sendJson({'type': 'scroll_fling', 'vx': 0.0, 'vy': v}),
        ),

        // Right click
        Expanded(
          child: GestureDetector(
            onTap: () => _click('RIGHT'),
            child: Container(
              margin: const EdgeInsets.fromLTRB(4, 24, 16, 24),
              decoration: BoxDecoration(
                color: Colors.transparent,
                border: Border.all(color: Colors.white24, width: 1.5),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.ads_click, color: Colors.white54, size: 32),
                    SizedBox(height: 8),
                    Text(
                      'RIGHT\nCLICK',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white54,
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
          ),
        ),
      ],
    );
  }

  Widget _buildBottomToolbar() {
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      color: AppTheme.toolbar,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _ToolbarBtn(
            icon: Icons.keyboard,
            tooltip: 'Keyboard',
            onTap: () => setState(() => _showKeyboard = !_showKeyboard),
            active: _showKeyboard,
          ),
          // Gyro active — tap to go back to touchpad mode
          _ToolbarBtn(
            icon: Icons.touch_app,
            tooltip: 'Switch to Touchpad',
            onTap: () => Navigator.of(context).pop(),
            active: true,
          ),
          _ToolbarBtn(
            icon: Icons.link_off,
            tooltip: 'Disconnect',
            onTap: _disconnect,
            color: Colors.redAccent,
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _gyroSub?.cancel();
    _gyro.dispose();
    _connSub?.cancel();
    super.dispose();
  }
}

// ── Scroll strip ──────────────────────────────────────────────────────────────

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

// ── Shared toolbar button ─────────────────────────────────────────────────────

class _ToolbarBtn extends StatelessWidget {
  const _ToolbarBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final iconColor = active ? Colors.blue : (color ?? Colors.white70);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 52,
          height: 52,
          child: Icon(icon, color: iconColor, size: 22),
        ),
      ),
    );
  }
}

// ── Gyro sensitivity bottom sheet ─────────────────────────────────────────

class _GyroSensSheet extends StatefulWidget {
  const _GyroSensSheet({required this.value, required this.onChanged});
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_GyroSensSheet> createState() => _GyroSensSheetState();
}

class _GyroSensSheetState extends State<_GyroSensSheet> {
  late double _val;

  @override
  void initState() {
    super.initState();
    _val = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Gyro Sensitivity',
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const Text(
                'Slow',
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
              Expanded(
                child: Slider(
                  value: _val,
                  min: 0.2,
                  max: 3.0,
                  divisions: 28,
                  activeColor: Colors.blue,
                  inactiveColor: AppTheme.divider,
                  onChanged: (v) {
                    setState(() => _val = v);
                    widget.onChanged(v);
                  },
                ),
              ),
              const Text(
                'Fast',
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ],
          ),
          Center(
            child: Text(
              '${_val.toStringAsFixed(1)}×',
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
