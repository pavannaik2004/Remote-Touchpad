import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/gesture_events.dart';
import '../services/gesture_recognizer.dart';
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
  // ── Gesture recognition ──────────────────────────────────────────────────────

  late final TouchpadGestureRecognizer _recognizer;
  StreamSubscription<GestureEvent>? _gestureSub;
  Timer? _tickTimer;

  // `tick()` needs a `now` in the SAME epoch as `Contact.timestamp` (which is
  // `PointerEvent.timeStamp`, i.e. time since the Flutter engine started) —
  // the recognizer subtracts the two directly (`now - downAt`) to drive
  // long-press and three-finger-hold. A zero-based counter here would make
  // that subtraction wildly negative and silently kill both gestures (this
  // is exactly the hardware-verified bug this field exists to prevent — do
  // not reintroduce one). We track the last real pointer timestamp plus how
  // much wall-clock time has elapsed since, so `now` keeps advancing between
  // pointer events (needed so a motionless finger still reaches the
  // long-press threshold) while staying anchored to the engine's epoch.
  Duration _lastEventStamp = Duration.zero;
  final Stopwatch _sinceLastEvent = Stopwatch();

  // ── UI state ──────────────────────────────────────────────────────────────────

  bool _showKeyboard = false;
  bool _connected = false;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<ConnStatus>? _statusSub;

  // ── Settings bottom sheet ────────────────────────────────────────────────────

  double _sensitivity = 1.5;

  @override
  void initState() {
    super.initState();
    _connected = widget.wsService.isConnected;
    _connSub = widget.wsService.connectionState.listen((s) {
      if (mounted) setState(() => _connected = s);
    });
    // A reconnect the PC refuses (e.g. "Forget devices") stops retrying and
    // reports unauthorized — go back and ask for the PIN instead of showing
    // "Reconnecting…" forever.
    _statusSub = widget.wsService.status.listen((s) {
      if (s == ConnStatus.unauthorized && mounted) {
        _disconnect(
          message: 'This PC no longer trusts this phone — '
              'connect again and enter the PIN to pair.',
        );
      }
    });

    _recognizer = TouchpadGestureRecognizer(sensitivity: _sensitivity);
    _gestureSub = _recognizer.events.listen(_onGesture);

    // Drive the recognizer's clock at 120 Hz. This both flushes accumulated
    // movement and fires the time-based transitions (long-press, 3-finger hold).
    // `now` is derived from the last real pointer timestamp plus elapsed
    // wall-clock time since — see _lastEventStamp/_sinceLastEvent above for
    // why this must NOT be a simple zero-based accumulator.
    _tickTimer = Timer.periodic(const Duration(microseconds: 8334), (_) {
      final now = _lastEventStamp + _sinceLastEvent.elapsed;
      _recognizer.tick(now);
    });

    // Keep screen on while touchpad is active
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
  }

  // ── Command helpers ──────────────────────────────────────────────────────────

  /// Send an arbitrary JSON packet to the server.
  void _sendJson(Map<String, dynamic> packet) =>
      widget.wsService.sendJson(packet);

  void _click(String btn) {
    HapticFeedback.lightImpact();
    _sendJson({'type': 'click', 'button': btn.toLowerCase()});
  }

  // ── Pointer event handlers ───────────────────────────────────────────────────

  Contact _contact(PointerEvent e) => Contact(
        id: e.pointer,
        position: e.localPosition,
        timestamp: e.timeStamp,
      );

  /// Anchors [_lastEventStamp] to this event's timestamp and restarts
  /// [_sinceLastEvent] from zero, so the next timer tick's `now` resumes
  /// counting forward from a fresh, real pointer timestamp instead of
  /// drifting further from one captured events ago. Called for every pointer
  /// event — down, move, up, and cancel alike.
  void _recordEventTime(PointerEvent e) {
    _lastEventStamp = e.timeStamp;
    _sinceLastEvent
      ..reset()
      ..start();
  }

  void _onPointerDown(PointerDownEvent e) {
    _recordEventTime(e);
    // A new touch cancels any inertia still running on the server.
    _sendJson({'type': 'scroll_fling', 'vx': 0.0, 'vy': 0.0});
    _recognizer.pointerDown(_contact(e));
  }

  void _onPointerMove(PointerMoveEvent e) {
    _recordEventTime(e);
    _recognizer.pointerMove(_contact(e));
  }

  void _onPointerUp(PointerUpEvent e) {
    _recordEventTime(e);
    _recognizer.pointerUp(e.pointer, e.timeStamp);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _recordEventTime(e);
    _recognizer.cancel();
  }

  /// Translates recognizer output into protocol packets. This is the only
  /// place in the widget that knows the wire format.
  void _onGesture(GestureEvent g) {
    switch (g) {
      case MoveGesture(:final dx, :final dy):
        _sendJson({'type': 'move', 'dx': dx, 'dy': dy});
      case ScrollGesture(:final dx, :final dy):
        _sendJson({'type': 'scroll', 'dx': dx, 'dy': dy});
      case FlingGesture(:final vx, :final vy):
        _sendJson({'type': 'scroll_fling', 'vx': vx, 'vy': vy});
      case ZoomGesture(:final phase, :final scale):
        _sendJson({'type': 'zoom', 'phase': phase.name, 'scale': scale});
      case ClickGesture(:final button):
        _click(button); // existing helper — adds haptics and sends the packet
      case DragGesture(:final phase):
        if (phase == DragPhase.start) HapticFeedback.mediumImpact();
        _sendJson({'type': 'drag', 'state': phase.name});
      case SwipeGesture(:final fingers, :final direction):
        final name = _swipeAction(fingers, direction);
        if (name != null) {
          HapticFeedback.lightImpact();
          _sendJson({'type': 'action', 'name': name});
        }
    }
  }

  /// Maps a swipe to a server action name, or null if unbound.
  String? _swipeAction(int fingers, SwipeDirection d) {
    if (fingers == 3) {
      return switch (d) {
        SwipeDirection.left => 'app_prev',
        SwipeDirection.right => 'app_next',
        SwipeDirection.up => 'task_view',
        SwipeDirection.down => 'win_d',
      };
    }
    if (fingers >= 4) {
      return switch (d) {
        SwipeDirection.left => 'desktop_prev',
        SwipeDirection.right => 'desktop_next',
        SwipeDirection.up => 'volume_up',
        SwipeDirection.down => 'volume_down',
      };
    }
    return null;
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
                    onSensitivityChanged: (v) => setState(() {
                      _sensitivity = v;
                      _recognizer.sensitivity = v;
                    }),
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

  void _disconnect({String? message}) {
    widget.wsService.disconnect();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Clear the whole stack: the gyro screen may be pushed on top of us when
    // the PC revokes this phone, and it must not survive underneath.
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => ConnectScreen(initialError: message)),
      (_) => false,
    );
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _tickTimer?.cancel();
    _gestureSub?.cancel();
    _recognizer.dispose();
    _connSub?.cancel();
    _statusSub?.cancel();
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
