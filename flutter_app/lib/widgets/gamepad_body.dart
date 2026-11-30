import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/key_names.dart';
import '../models/tab_model.dart';
import '../services/gyro_service.dart';
import '../services/held_keys.dart';
import '../theme.dart';
import 'dpad.dart';
import 'pad_button.dart';
import 'settings_body.dart';
import 'touch_fx.dart';

typedef _Pad = ({String up, String down, String left, String right});

_Pad _pad(GamepadLayout layout) => switch (layout) {
      GamepadLayout.arrows => (
          up: 'up',
          down: 'down',
          left: 'left',
          right: 'right',
        ),
      GamepadLayout.wasd => (up: 'w', down: 's', left: 'a', right: 'd'),
    };

/// Which key each controller button holds. Face buttons by position:
/// `south` bottom, `east` right, `west` left, `north` top.
typedef _Buttons = ({
  String south,
  String east,
  String west,
  String north,
  String lb,
  String rb,
  String lt,
  String rt,
  String view,
  String menu,
});

_Buttons _buttons(GamepadLayout layout) => switch (layout) {
      // Retro / emulator style.
      GamepadLayout.arrows => (
          south: 'z',
          east: 'x',
          west: 'a',
          north: 's',
          lb: 'q',
          rb: 'w',
          lt: 'shift',
          rt: 'space',
          view: 'esc',
          menu: 'enter',
        ),
      // PC-game style.
      GamepadLayout.wasd => (
          south: 'space',
          east: 'c',
          west: 'r',
          north: 'f',
          lb: 'q',
          rb: 'e',
          lt: 'shift',
          rt: 'ctrl',
          view: 'tab',
          menu: 'esc',
        ),
    };

List<String> _buttonKeys(GamepadLayout layout) {
  final b = _buttons(layout);
  return [
    b.south, b.east, b.west, b.north, //
    b.lb, b.rb, b.lt, b.rt, b.view, b.menu,
  ];
}

/// Every key [layout] can hold: its four pad keys, then its buttons.
List<String> gamepadKeys(GamepadLayout layout) {
  final p = _pad(layout);
  return [p.up, p.down, p.left, p.right, ..._buttonKeys(layout)];
}

// Face-button accents, by position.
const _north = Color(0xFFFACC15);
const _east = Color(0xFFF43F5E);
const _south = Color(0xFF22C55E);
const _west = Color(0xFF3B82F6);
const _shoulder = Color(0xFF94A3B8);
const _centre = Color(0xFF64748B);
// Touch-trail accents: left hand (pad side) and right hand.
const _leftFx = DPad.accent;
const _rightFx = Color(0xFF22D3EE);

/// The Gamepad tab: laid out like a controller — triggers and bumpers along
/// the top, an 8-way cross pad on the left, four face buttons on the right and
/// view / menu buttons between them — whose keys stay down on the PC while a
/// finger is on them. It locks the phone to landscape while mounted and puts
/// every orientation back on dispose.
///
/// With **Gyro** on (`TabsController.gamepadGyro`), tilting the phone moves
/// the PC cursor like the Air-mouse tab, so a game can be aimed while the
/// thumbs stay on the controls. The gyro runs only while the body is mounted,
/// the toggle is on and the app is visible.
///
/// Held-key safety (the PC must never be left with a key stuck down):
///  * while anything is held, a 500 ms timer re-sends `key_down` for each held
///    key; the PC releases any key it hasn't heard about for 1.5 s, so a Wi-Fi
///    drop or a crash lets go within ~1.5 s;
///  * the timer runs only while a key is held;
///  * `dispose` releases everything synchronously — tab switch, ▦ overview
///    and the app being hidden all drop this body;
///  * switching layout releases everything before the new keys appear;
///  * hiding the app releases everything at once. The shell also drops the
///    body on hide, but on a device that rebuild can't run (frames are
///    already off), so without this the heartbeat would keep a key held
///    from the background.
class GamepadBody extends StatefulWidget {
  const GamepadBody({
    super.key,
    required this.send,
    required this.tabs,
    this.gyroFactory = GyroService.new,
  });

  final void Function(Map<String, dynamic> packet) send;
  final TabsController tabs;

  /// Builds the gyroscope source; tests pass a fake.
  final GyroService Function() gyroFactory;

  static const heartbeat = Duration(milliseconds: 500);

  @override
  State<GamepadBody> createState() => _GamepadBodyState();
}

class _GamepadBodyState extends State<GamepadBody> {
  final _held = HeldKeys();
  Timer? _heartbeat;
  late GamepadLayout _layout;
  late final AppLifecycleListener _lifecycle;
  GyroService? _gyro;
  StreamSubscription<(int, int)>? _gyroSub;
  bool _visible = true;
  bool _landscape = true;

  TabsController get _tabs => widget.tabs;

  @override
  void initState() {
    super.initState();
    _layout = _tabs.gamepadLayout;
    _lifecycle = AppLifecycleListener(onHide: _onHide, onShow: _onShow);
    _tabs.addListener(_onTabs);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _syncGyro();
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabs);
    _lifecycle.dispose();
    _releaseAll();
    _stopGyro();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    super.dispose();
  }

  void _onHide() {
    _releaseAll();
    _visible = false;
    _syncGyro();
  }

  void _onShow() {
    _visible = true;
    _syncGyro();
  }

  /// Settings can change while mounted (the ⚙ sheet): follow them.
  void _onTabs() {
    if (!mounted) return;
    final layout = _tabs.gamepadLayout;
    if (layout != _layout) _releaseAll();
    _syncGyro();
    setState(() => _layout = layout);
  }

  void _syncGyro() {
    final want = _tabs.gamepadGyro && _visible;
    if (want && _gyro == null) {
      final g = widget.gyroFactory();
      g.start();
      _gyroSub = g.deltas.listen(_onGyro);
      _gyro = g;
    } else if (!want) {
      _stopGyro();
    }
    _gyro
      ?..sensitivity = _tabs.gamepadGyroSensitivity
      ..isLandscape = _landscape;
  }

  void _stopGyro() {
    _gyroSub?.cancel();
    _gyroSub = null;
    _gyro?.dispose();
    _gyro = null;
  }

  void _onGyro((int, int) d) {
    final (dx, dy) = d;
    widget.send({
      'type': 'move',
      'dx': (_tabs.gamepadGyroInvertX ? -dx : dx).toDouble(),
      'dy': (_tabs.gamepadGyroInvertY ? -dy : dy).toDouble(),
    });
  }

  void _releaseAll() {
    _sendAll(_held.releaseAll());
    _syncTimer();
  }

  void _sendAll(List<Map<String, dynamic>> packets) {
    for (final p in packets) {
      widget.send(p);
    }
  }

  void _syncTimer() {
    if (_held.isEmpty) {
      _heartbeat?.cancel();
      _heartbeat = null;
    } else {
      _heartbeat ??= Timer.periodic(
          GamepadBody.heartbeat, (_) => _sendAll(_held.heartbeat()));
    }
  }

  void _down(String key) {
    if (_tabs.gamepadHaptics) HapticFeedback.selectionClick();
    _sendAll(_held.down(key));
    _syncTimer();
  }

  void _up(String key) {
    _sendAll(_held.up(key));
    _syncTimer();
  }

  /// The listener ([_onTabs]) releases held keys and rebuilds.
  void _setLayout(GamepadLayout layout) => _tabs.setGamepadLayout(layout);

  @override
  Widget build(BuildContext context) {
    // Gyro axes depend on how the phone is held; until the landscape lock
    // has rotated the screen it may still be portrait.
    _landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    _gyro?.isLandscape = _landscape;
    final pad = _pad(_layout);
    final b = _buttons(_layout);
    final dpad = DPad(
      key: const Key('gamepad.dpad'),
      up: pad.up,
      down: pad.down,
      left: pad.left,
      right: pad.right,
      onDown: _down,
      onUp: _up,
    );

    Widget btn(String k, Color accent, PadShape shape, [String? caption]) =>
        PadButton(
          key: Key('gamepad.btn.$k'),
          label: keyLabel(k),
          caption: caption,
          accent: accent,
          shape: shape,
          onDown: () => _down(k),
          onUp: () => _up(k),
        );

    Widget shoulders(String trigger, String bumper, String tCap, String bCap,
        {required bool left}) {
      final t = Expanded(
          flex: 4, child: btn(trigger, _shoulder, PadShape.shoulder, tCap));
      final bb = Expanded(
          flex: 5, child: btn(bumper, _shoulder, PadShape.shoulder, bCap));
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: left
            ? [t, const SizedBox(width: 8), bb]
            : [bb, const SizedBox(width: 8), t],
      );
    }

    final face = _FaceCluster(
      north: btn(b.north, _north, PadShape.face),
      east: btn(b.east, _east, PadShape.face),
      south: btn(b.south, _south, PadShape.face),
      west: btn(b.west, _west, PadShape.face),
    );

    final centre = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 64,
              height: 36,
              child: btn(b.view, _centre, PadShape.pill),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 64,
              height: 36,
              child: btn(b.menu, _centre, PadShape.pill),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _GyroToggle(
              on: _tabs.gamepadGyro,
              onChanged: _tabs.setGamepadGyro,
            ),
            const SizedBox(width: 10),
            _RoundIconButton(
              key: const Key('gamepad.settings'),
              icon: Icons.settings,
              tooltip: 'Gamepad settings',
              onTap: () => showGamepadSettingsSheet(context, _tabs),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _LayoutToggle(layout: _layout, onChanged: _setLayout),
      ],
    );

    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          radius: 1.2,
          colors: [Color(0xFF17171B), AppTheme.black],
        ),
      ),
      child: TouchFx(
        enabled: _tabs.gamepadEffects,
        colorAt: (p, size) => p.dx < size.width / 2 ? _leftFx : _rightFx,
        // Keyed by layout: switching rebuilds the buttons rather than reusing
        // a pressed one under a new key.
        child: KeyedSubtree(
          key: ValueKey(_layout),
          child: LayoutBuilder(builder: (context, c) {
            final landscape = c.maxWidth > c.maxHeight;
            final gap = landscape ? c.maxWidth * 0.22 : 16.0;
            final top = SizedBox(
              height: (c.maxHeight * 0.17).clamp(40.0, 72.0),
              child: Row(
                children: [
                  Expanded(
                    child: shoulders(b.lt, b.lb, 'LT', 'LB', left: true),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    child: shoulders(b.rt, b.rb, 'RT', 'RB', left: false),
                  ),
                ],
              ),
            );
            // Portrait is only a fallback for the moment before the phone
            // finishes rotating to landscape.
            final controls = landscape
                ? Row(
                    children: [
                      Expanded(child: dpad),
                      SizedBox(width: gap, child: centre),
                      Expanded(child: face),
                    ],
                  )
                : Column(
                    children: [
                      centre,
                      const SizedBox(height: 12),
                      Expanded(child: dpad),
                      const SizedBox(height: 12),
                      Expanded(child: face),
                    ],
                  );
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                children: [
                  top,
                  const SizedBox(height: 12),
                  Expanded(child: controls),
                ],
              ),
            );
          }),
        ),
      ),
    );
  }
}

/// Four face buttons in a diamond, sized to the largest square that fits.
class _FaceCluster extends StatelessWidget {
  const _FaceCluster({
    required this.north,
    required this.east,
    required this.south,
    required this.west,
  });

  final Widget north, east, south, west;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(builder: (context, c) {
          final d = c.biggest.shortestSide * 0.36;
          Widget at(Alignment a, Widget w) => Align(
                alignment: a,
                child: SizedBox.square(dimension: d, child: w),
              );
          return Stack(
            children: [
              at(Alignment.topCenter, north),
              at(Alignment.centerRight, east),
              at(Alignment.bottomCenter, south),
              at(Alignment.centerLeft, west),
            ],
          );
        }),
      ),
    );
  }
}

/// Compact Arrows | WASD switch.
class _LayoutToggle extends StatelessWidget {
  const _LayoutToggle({required this.layout, required this.onChanged});

  final GamepadLayout layout;
  final ValueChanged<GamepadLayout> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget seg(GamepadLayout v, String text) {
      final on = v == layout;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(v),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: on ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            text,
            key: Key('gamepad.layout.${v.name}'),
            style: TextStyle(
              color: on ? Colors.black : Colors.white60,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C20),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            seg(GamepadLayout.arrows, 'Arrows'),
            seg(GamepadLayout.wasd, 'WASD'),
          ],
        ),
      ),
    );
  }
}

/// The Gyro on/off pill: lights up while tilting moves the cursor.
class _GyroToggle extends StatelessWidget {
  const _GyroToggle({required this.on, required this.onChanged});

  final bool on;
  final ValueChanged<bool> onChanged;

  static const _accent = Color(0xFF22D3EE);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      toggled: on,
      label: 'Gyro mouse',
      child: GestureDetector(
        key: const Key('gamepad.gyro'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!on),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? _accent.withValues(alpha: 0.18) : const Color(0xFF1C1C20),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? _accent : Colors.white12),
            boxShadow: on
                ? [
                    BoxShadow(
                      color: _accent.withValues(alpha: 0.45),
                      blurRadius: 14,
                    ),
                  ]
                : const [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.screen_rotation_alt,
                size: 16,
                color: on ? _accent : Colors.white54,
              ),
              const SizedBox(width: 6),
              Text(
                on ? 'Gyro on' : 'Gyro',
                style: TextStyle(
                  color: on ? _accent : Colors.white60,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C20),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white12),
          ),
          child: Icon(icon, size: 18, color: Colors.white70),
        ),
      ),
    );
  }
}
