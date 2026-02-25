import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/websocket_service.dart';
import '../theme.dart';
import '../widgets/keyboard_panel.dart';
import 'connect_screen.dart';
import 'gyro_screen.dart';

class TouchpadScreen extends StatefulWidget {
  const TouchpadScreen({
    super.key,
    required this.wsService,
    required this.serverIp,
  });

  final WebSocketService wsService;
  final String serverIp;

  @override
  State<TouchpadScreen> createState() => _TouchpadScreenState();
}

class _TouchpadScreenState extends State<TouchpadScreen> {
  // ── Active pointers ──────────────────────────────────────────────────────────

  final Map<int, Offset> _pointers = {};
  int get _fingerCount => _pointers.length;

  // Per-pointer previous positions for delta calculation
  final Map<int, Offset> _prevPositions = {};

  // Tap detection
  DateTime? _tapDownTime;
  Offset? _tapDownPos;
  static const double _tapMoveThreshold = 12.0;
  static const int _tapMaxMs = 250;
  static const int _longPressMs = 500;
  bool _dragging = false;
  Timer? _longPressTimer;

  // Two-finger scroll state
  double _twoFingerStartY = 0;
  bool _scrollMode = false;
  static const double _scrollThreshold = 10.0;

  // Last scroll delta – sent as SCROLL_FLING velocity when finger lifts
  double _lastScrollDelta = 0;

  // Three/four-finger swipe state
  double _multiFingerStartY = 0;
  bool _multiFingerSwiped = false;
  static const double _swipeThreshold = 22.0;

  // ── UI state ──────────────────────────────────────────────────────────────────

  bool _showKeyboard = false;
  bool _connected = false;
  StreamSubscription<bool>? _connSub;

  // ── Settings bottom sheet ────────────────────────────────────────────────────

  double _sensitivity = 1.5;

  // Movement accumulation — flushed to the server by the 120 Hz timer.
  // Accumulating here rather than sending on every pointer event ensures a
  // constant-rate packet stream and prevents burst spikes.
  double _pendingDx = 0.0;
  double _pendingDy = 0.0;
  Timer? _moveTimer;

  // ── Double-tap-drag ────────────────────────────────────────────────────────
  // macOS-trackpad-style: quick tap then tap-and-hold within the window → drag.

  /// Time the last valid single-finger tap lifted (used to detect double-tap-drag).
  DateTime? _lastTapLiftTime;
  static const int _doubleTapDragMs = 300;

  /// True when the current drag was initiated by double-tap (not long-press).
  bool _doubleTapDragging = false;

  // ── Two-finger tap (right click) tracking ────────────────────────────

  DateTime? _twoFingerDownTime;
  bool _twoFingerMoved = false;
  bool _twoFingerWasActive = false;
  @override
  void initState() {
    super.initState();
    _connected = widget.wsService.isConnected;
    _connSub = widget.wsService.connectionState.listen((s) {
      if (mounted) setState(() => _connected = s);
    });

    // Start 120 Hz movement-flush timer. It only sends when there is
    // accumulated delta, so it is a no-op when the finger is not moving.
    _moveTimer = Timer.periodic(
      const Duration(microseconds: 8334), // ~120 Hz
      (_) => _flushMove(),
    );

    // Keep screen on while touchpad is active
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
  }

  // ── Command helpers ──────────────────────────────────────────────────────────

  /// Send an arbitrary JSON packet to the server.
  void _sendJson(Map<String, dynamic> packet) =>
      widget.wsService.sendJson(packet);

  /// Flush accumulated movement delta as a single JSON packet (~120 Hz).
  /// Only sends when there is meaningful pending movement.
  void _flushMove() {
    if (_pendingDx.abs() > 0.05 || _pendingDy.abs() > 0.05) {
      widget.wsService.sendJson({
        'type': 'move',
        'dx': double.parse(_pendingDx.toStringAsFixed(2)),
        'dy': double.parse(_pendingDy.toStringAsFixed(2)),
      });
      _pendingDx = 0.0;
      _pendingDy = 0.0;
    }
  }

  /// Accumulate relative movement; the 120 Hz timer sends it to the server.
  void _move(double dx, double dy) {
    _pendingDx += dx;
    _pendingDy += dy;
  }

  void _click(String btn) {
    HapticFeedback.lightImpact();
    _sendJson({'type': 'click', 'button': btn.toLowerCase()});
  }

  void _scroll(double value) => _sendJson({'type': 'scroll', 'value': value});

  void _scrollFling(double velocity) =>
      _sendJson({'type': 'scroll_fling', 'velocity': velocity});

  // ── Pointer event handlers ───────────────────────────────────────────────────

  void _onPointerDown(PointerDownEvent e) {
    // Cancel any server-side scroll fling on new touch
    _sendJson({'type': 'scroll_fling', 'velocity': 0.0});
    _pointers[e.pointer] = e.localPosition;
    _prevPositions[e.pointer] = e.localPosition;

    if (_fingerCount == 1) {
      _tapDownTime = DateTime.now();
      _tapDownPos = e.localPosition;

      // ── Double-tap-drag detection ─────────────────────────────────────────
      // If a quick tap just finished within the detection window, begin drag
      // immediately instead of waiting for a long-press.
      if (_lastTapLiftTime != null &&
          _tapDownTime!.difference(_lastTapLiftTime!).inMilliseconds <
              _doubleTapDragMs) {
        _dragging = true;
        _doubleTapDragging = true;
        _lastTapLiftTime = null;
        HapticFeedback.mediumImpact();
        _sendJson({'type': 'drag', 'state': 'start'});
        // No long-press timer needed – drag is already active
      } else {
        _dragging = false;
        _doubleTapDragging = false;
        _lastTapLiftTime = null;
        _longPressTimer = Timer(const Duration(milliseconds: _longPressMs), () {
          if (_fingerCount == 1 && !_dragging) {
            _dragging = true;
            HapticFeedback.mediumImpact();
            _sendJson({'type': 'drag', 'state': 'start'});
          }
        });
      }
    } else if (_fingerCount == 2) {
      _longPressTimer?.cancel();
      _twoFingerDownTime = DateTime.now();
      _twoFingerMoved = false;
      _twoFingerWasActive = true;
      _twoFingerStartY =
          (_pointers.values.map((o) => o.dy).reduce((a, b) => a + b)) / 2;
      _scrollMode = false;
    } else if (_fingerCount >= 3) {
      _longPressTimer?.cancel();
      _multiFingerStartY =
          _pointers.values.map((o) => o.dy).reduce((a, b) => a + b) /
          _fingerCount;
      _multiFingerSwiped = false;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;

    final count = _fingerCount;

    if (count == 1) {
      final prev = _prevPositions[e.pointer] ?? e.localPosition;
      final dx = (e.localPosition.dx - prev.dx) * _sensitivity;
      final dy = (e.localPosition.dy - prev.dy) * _sensitivity;

      // Cancel long press if finger moves too much before threshold fires
      if (_tapDownPos != null) {
        final dist = (e.localPosition - _tapDownPos!).distance;
        if (dist > _tapMoveThreshold) {
          _longPressTimer?.cancel();
          _tapDownPos = null;
        }
      }

      if (dx.abs() > 0.1 || dy.abs() > 0.1) {
        _move(dx, dy);
      }
    } else if (count == 2) {
      final avgY =
          _pointers.values.map((o) => o.dy).reduce((a, b) => a + b) / 2;
      final totalDelta = avgY - _twoFingerStartY;

      if (!_scrollMode && totalDelta.abs() > _scrollThreshold) {
        _scrollMode = true;
        _twoFingerMoved = true;
        _twoFingerStartY = avgY;
      }

      if (_scrollMode) {
        final prev = _prevPositions[e.pointer] ?? e.localPosition;
        final dy = (e.localPosition.dy - prev.dy);
        if (dy.abs() > 0.1) {
          // Positive dy (swipe down) → positive scroll value (scroll up)
          final delta = dy * 1.5;
          _lastScrollDelta = delta;
          _scroll(delta);
        }
      }
    } else if (count >= 3 && !_multiFingerSwiped) {
      final avgY =
          _pointers.values.map((o) => o.dy).reduce((a, b) => a + b) / count;
      final delta = _multiFingerStartY - avgY; // positive = swipe up

      if (delta.abs() > _swipeThreshold) {
        _multiFingerSwiped = true;
        if (count == 3) {
          if (delta > 0) {
            HapticFeedback.lightImpact();
            _sendJson({'type': 'action', 'name': 'alt_tab'});
          } else {
            HapticFeedback.lightImpact();
            _sendJson({'type': 'action', 'name': 'win_d'});
          }
        } else if (count >= 4) {
          if (delta > 0) {
            HapticFeedback.lightImpact();
            _sendJson({'type': 'action', 'name': 'volume_up'});
          } else {
            HapticFeedback.lightImpact();
            _sendJson({'type': 'action', 'name': 'volume_down'});
          }
        }
      }
    }

    _prevPositions[e.pointer] = e.localPosition;
  }

  void _onPointerUp(PointerUpEvent e) {
    final wasOne = _fingerCount == 1;
    final wasTwoFinger = _fingerCount == 2;
    _pointers.remove(e.pointer);
    _prevPositions.remove(e.pointer);

    if (wasOne && _fingerCount == 0) {
      _longPressTimer?.cancel();

      if (_dragging) {
        _dragging = false;
        _doubleTapDragging = false;
        _lastTapLiftTime = null; // drag end is not a tap for double-tap-drag
        _sendJson({'type': 'drag', 'state': 'end'});
        _twoFingerWasActive = false;
        return;
      }

      // Two-finger tap → right click
      if (_twoFingerWasActive && !_twoFingerMoved) {
        final elapsed = _twoFingerDownTime == null
            ? 999
            : DateTime.now().difference(_twoFingerDownTime!).inMilliseconds;
        if (elapsed < 350) {
          _click('RIGHT');
          _twoFingerWasActive = false;
          _twoFingerDownTime = null;
          _tapDownTime = null;
          _tapDownPos = null;
          return;
        }
      }
      _twoFingerWasActive = false;
      _twoFingerDownTime = null;

      // Single-finger tap → left click
      if (_tapDownTime != null) {
        final elapsed = DateTime.now().difference(_tapDownTime!).inMilliseconds;
        if (elapsed < _tapMaxMs && _tapDownPos != null) {
          // Record lift time so the next pointer-down can detect double-tap-drag
          _lastTapLiftTime = DateTime.now();
          _click('LEFT');
        }
      }
      _tapDownTime = null;
      _tapDownPos = null;
    } else if (wasTwoFinger && _scrollMode) {
      _scrollMode = false;
      // Amplify last delta for a strong initial fling kick, server decays it
      _scrollFling(_lastScrollDelta * 5.0);
      _lastScrollDelta = 0;
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers.remove(e.pointer);
    _prevPositions.remove(e.pointer);
    _longPressTimer?.cancel();
    if (_dragging) {
      _dragging = false;
      _doubleTapDragging = false;
      _lastTapLiftTime = null;
      _sendJson({'type': 'drag', 'state': 'end'});
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: OrientationBuilder(
          builder: (context, orientation) {
            final isLandscape = orientation == Orientation.landscape;
            return Stack(
              children: [
                // ── Touchpad surface ─────────────────────────────────────────
                Positioned.fill(
                  child: Listener(
                    onPointerDown: _onPointerDown,
                    onPointerMove: _onPointerMove,
                    onPointerUp: _onPointerUp,
                    onPointerCancel: _onPointerCancel,
                    behavior: HitTestBehavior.opaque,
                    child: GestureDetector(
                      child: Container(
                        margin: isLandscape
                            ? const EdgeInsets.fromLTRB(12, 56, 68, 12)
                            : const EdgeInsets.fromLTRB(12, 56, 12, 72),
                        decoration: BoxDecoration(
                          color: Colors.black,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppTheme.divider, width: 1),
                        ),
                      ),
                    ),
                  ),
                ),

                // ── Top status bar ────────────────────────────────────────────
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _StatusBar(
                    connected: _connected,
                    serverIp: widget.serverIp,
                    sensitivity: _sensitivity,
                    onSensitivityChanged: (v) =>
                        setState(() => _sensitivity = v),
                  ),
                ),

                // ── Toolbar (bottom in portrait, right side in landscape) ─────
                if (isLandscape)
                  Positioned(
                    top: 48, // below status bar
                    right: 0,
                    bottom: 0,
                    child: _SideToolbar(
                      showKeyboard: _showKeyboard,
                      onKeyboardToggle: () =>
                          setState(() => _showKeyboard = !_showKeyboard),
                      onGyroToggle: _openGyroMode,
                      onDisconnect: _disconnect,
                    ),
                  )
                else
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: _BottomToolbar(
                      showKeyboard: _showKeyboard,
                      onKeyboardToggle: () =>
                          setState(() => _showKeyboard = !_showKeyboard),
                      onGyroToggle: _openGyroMode,
                      onDisconnect: _disconnect,
                    ),
                  ),

                // ── Keyboard panel ────────────────────────────────────────────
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
            );
          },
        ),
      ),
    );
  }

  void _openGyroMode() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GyroScreen(wsService: widget.wsService),
      ),
    );
  }

  void _disconnect() {
    widget.wsService.disconnect();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute(builder: (_) => const ConnectScreen()));
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _longPressTimer?.cancel();
    _moveTimer?.cancel();
    _connSub?.cancel();
    if (_dragging) _sendJson({'type': 'drag', 'state': 'end'});
    _lastTapLiftTime = null;
    super.dispose();
  }
}

// ── Status bar ────────────────────────────────────────────────────────────────

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.connected,
    required this.serverIp,
    required this.sensitivity,
    required this.onSensitivityChanged,
  });

  final bool connected;
  final String serverIp;
  final double sensitivity;
  final ValueChanged<double> onSensitivityChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      color: AppTheme.toolbar,
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: connected ? Colors.blue : Colors.redAccent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            connected ? serverIp : 'Reconnecting…',
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.tune, size: 20, color: Colors.white54),
            tooltip: 'Sensitivity',
            onPressed: () => _showSettings(context),
          ),
        ],
      ),
    );
  }

  void _showSettings(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _SensitivitySheet(
        value: sensitivity,
        onChanged: onSensitivityChanged,
      ),
    );
  }
}

class _SensitivitySheet extends StatefulWidget {
  const _SensitivitySheet({required this.value, required this.onChanged});
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_SensitivitySheet> createState() => _SensitivitySheetState();
}

class _SensitivitySheetState extends State<_SensitivitySheet> {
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
            'Cursor Sensitivity',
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
                  min: 0.3,
                  max: 3.0,
                  divisions: 27,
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

// ── Side toolbar (landscape) ─────────────────────────────────────────────────

class _SideToolbar extends StatelessWidget {
  const _SideToolbar({
    required this.showKeyboard,
    required this.onKeyboardToggle,
    required this.onGyroToggle,
    required this.onDisconnect,
  });

  final bool showKeyboard;
  final VoidCallback onKeyboardToggle;
  final VoidCallback onGyroToggle;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 56,
      padding: const EdgeInsets.symmetric(vertical: 8),
      color: AppTheme.toolbar,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _ToolbarBtn(
            icon: Icons.keyboard,
            tooltip: 'Keyboard',
            onTap: onKeyboardToggle,
            active: showKeyboard,
          ),
          _ToolbarBtn(
            icon: Icons.threed_rotation,
            tooltip: 'Gyro Mode',
            onTap: onGyroToggle,
          ),
          _ToolbarBtn(
            icon: Icons.link_off,
            tooltip: 'Disconnect',
            onTap: onDisconnect,
            color: Colors.redAccent,
          ),
        ],
      ),
    );
  }
}

// ── Bottom toolbar ────────────────────────────────────────────────────────────

class _BottomToolbar extends StatelessWidget {
  const _BottomToolbar({
    required this.showKeyboard,
    required this.onKeyboardToggle,
    required this.onGyroToggle,
    required this.onDisconnect,
  });

  final bool showKeyboard;
  final VoidCallback onKeyboardToggle;
  final VoidCallback onGyroToggle;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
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
            onTap: onKeyboardToggle,
            active: showKeyboard,
          ),
          _ToolbarBtn(
            icon: Icons.threed_rotation,
            tooltip: 'Gyro Mode',
            onTap: onGyroToggle,
          ),
          _ToolbarBtn(
            icon: Icons.link_off,
            tooltip: 'Disconnect',
            onTap: onDisconnect,
            color: Colors.redAccent,
          ),
        ],
      ),
    );
  }
}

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
