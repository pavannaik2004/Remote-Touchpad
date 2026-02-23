import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/gyro_service.dart';
import '../services/tcp_service.dart';
import '../theme.dart';
import '../widgets/keyboard_panel.dart';

class GyroScreen extends StatefulWidget {
  const GyroScreen({super.key, required this.tcpService});

  final TcpService tcpService;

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
    _connected = widget.tcpService.isConnected;
    _connSub = widget.tcpService.connectionState.listen((s) {
      if (mounted) setState(() => _connected = s);
    });
    _gyro.start();
    _gyroSub = _gyro.deltas.listen((delta) {
      final (dx, dy) = delta;
      widget.tcpService.send('MOVE:$dx:$dy');
    });
  }

  void _send(String cmd) => widget.tcpService.send(cmd);

  void _click(String btn) {
    HapticFeedback.lightImpact();
    _send('CLICK:$btn');
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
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

            // Scroll strip on right edge
            Positioned(
              top: 80,
              bottom: 72,
              right: 0,
              child: _ScrollStrip(onScroll: (v) => _send('SCROLL:$v')),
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
              onSendKey: (text) => _send('KEY:$text'),
              onEnter: () => _send('ENTER'),
              onBackspace: () => _send('BACKSPACE'),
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
          // Back to touchpad
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white54, size: 20),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 4),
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
          const Text(
            'Sensitivity',
            style: TextStyle(color: Colors.white38, fontSize: 11),
          ),
          SizedBox(
            width: 120,
            child: Slider(
              value: _gyro.sensitivity,
              min: 0.2,
              max: 3.0,
              divisions: 28,
              activeColor: Colors.blue,
              inactiveColor: AppTheme.divider,
              onChanged: (v) {
                setState(() => _gyro.sensitivity = v);
              },
            ),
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
              margin: const EdgeInsets.fromLTRB(16, 24, 8, 24),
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

        // Right click
        Expanded(
          child: GestureDetector(
            onTap: () => _click('RIGHT'),
            child: Container(
              margin: const EdgeInsets.fromLTRB(8, 24, 16, 24),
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
            icon: Icons.mouse,
            tooltip: 'Left Click',
            onTap: () => _click('LEFT'),
          ),
          _ToolbarBtn(
            icon: Icons.ads_click,
            tooltip: 'Right Click',
            onTap: () => _click('RIGHT'),
          ),
          _ToolbarBtn(
            icon: Icons.keyboard,
            tooltip: 'Keyboard',
            onTap: () => setState(() => _showKeyboard = !_showKeyboard),
            active: _showKeyboard,
          ),
          _ToolbarBtn(
            icon: Icons.screen_rotation,
            tooltip: 'Gyro Mode (active)',
            onTap: () {},
            active: true,
          ),
          _ToolbarBtn(
            icon: Icons.link_off,
            tooltip: 'Back to Touchpad',
            onTap: () => Navigator.of(context).pop(),
            color: Colors.white38,
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _gyroSub?.cancel();
    _gyro.dispose();
    _connSub?.cancel();
    super.dispose();
  }
}

// ── Scroll strip ──────────────────────────────────────────────────────────────

class _ScrollStrip extends StatefulWidget {
  const _ScrollStrip({required this.onScroll});
  final void Function(int value) onScroll;

  @override
  State<_ScrollStrip> createState() => _ScrollStripState();
}

class _ScrollStripState extends State<_ScrollStrip> {
  double? _startY;
  double _thumbY = 0.5; // 0.0 = top, 1.0 = bottom

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onVerticalDragStart: (d) => _startY = d.localPosition.dy,
      onVerticalDragUpdate: (d) {
        if (_startY == null) return;
        final dy = d.localPosition.dy - _startY!;
        _startY = d.localPosition.dy;

        // Update thumb visual position
        final h = context.size?.height ?? 200;
        setState(() => _thumbY = (_thumbY + dy / h).clamp(0.0, 1.0));

        // Scroll: drag up = positive, drag down = negative
        final scrollAmt = (-dy * 0.3).round();
        if (scrollAmt != 0) widget.onScroll(scrollAmt);
      },
      child: Container(
        width: 28,
        decoration: BoxDecoration(
          color: AppTheme.card,
          borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final thumbTop = _thumbY * (constraints.maxHeight - 32);
            return Stack(
              children: [
                Positioned(
                  top: thumbTop,
                  left: 8,
                  right: 8,
                  child: Container(
                    height: 32,
                    decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ],
            );
          },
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
