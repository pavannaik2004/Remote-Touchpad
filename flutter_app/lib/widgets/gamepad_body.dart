import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/key_names.dart';
import '../models/tab_model.dart';
import '../services/held_keys.dart';
import '../theme.dart';
import 'dpad.dart';
import 'press_button.dart';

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

List<String> _buttons(GamepadLayout layout) => switch (layout) {
      GamepadLayout.arrows => ['space', 'enter', 'z', 'x', 'shift', 'esc'],
      GamepadLayout.wasd => ['space', 'shift', 'ctrl', 'e', 'q', 'r', 'esc'],
    };

/// Every key [layout] can hold: its four pad keys, then its buttons.
List<String> gamepadKeys(GamepadLayout layout) {
  final p = _pad(layout);
  return [p.up, p.down, p.left, p.right, ..._buttons(layout)];
}

/// The Gamepad tab: an 8-way pad and action buttons whose keys stay down on
/// the PC while a finger is on them.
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
  const GamepadBody({super.key, required this.send, required this.tabs});

  final void Function(Map<String, dynamic> packet) send;
  final TabsController tabs;

  static const heartbeat = Duration(milliseconds: 500);

  @override
  State<GamepadBody> createState() => _GamepadBodyState();
}

class _GamepadBodyState extends State<GamepadBody> {
  final _held = HeldKeys();
  Timer? _heartbeat;
  late GamepadLayout _layout;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _layout = widget.tabs.gamepadLayout;
    _lifecycle = AppLifecycleListener(onHide: _releaseAll);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _releaseAll();
    super.dispose();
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
    HapticFeedback.selectionClick();
    _sendAll(_held.down(key));
    _syncTimer();
  }

  void _up(String key) {
    _sendAll(_held.up(key));
    _syncTimer();
  }

  void _setLayout(GamepadLayout layout) {
    if (layout == _layout) return;
    _releaseAll();
    widget.tabs.setGamepadLayout(layout);
    setState(() => _layout = layout);
  }

  @override
  Widget build(BuildContext context) {
    final pad = _pad(_layout);
    final dpad = DPad(
      key: const Key('gamepad.dpad'),
      up: pad.up,
      down: pad.down,
      left: pad.left,
      right: pad.right,
      onDown: _down,
      onUp: _up,
    );
    // Keyed by layout: switching rebuilds the buttons rather than reusing a
    // pressed one under a new key.
    final buttons = KeyedSubtree(
      key: ValueKey(_layout),
      child: _buttonGrid(_buttons(_layout)),
    );
    final toggle = SegmentedButton<GamepadLayout>(
      segments: const [
        ButtonSegment(
          value: GamepadLayout.arrows,
          label: Text('Arrows', key: Key('gamepad.layout.arrows')),
        ),
        ButtonSegment(
          value: GamepadLayout.wasd,
          label: Text('WASD', key: Key('gamepad.layout.wasd')),
        ),
      ],
      selected: {_layout},
      showSelectedIcon: false,
      onSelectionChanged: (s) => _setLayout(s.first),
    );

    return Container(
      color: AppTheme.surface,
      padding: const EdgeInsets.all(8),
      child: LayoutBuilder(builder: (context, c) {
        final landscape = c.maxWidth > c.maxHeight;
        if (landscape) {
          return Row(
            children: [
              Expanded(child: dpad),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  children: [
                    toggle,
                    const SizedBox(height: 8),
                    Expanded(child: buttons),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            toggle,
            const SizedBox(height: 8),
            Expanded(child: dpad),
            const SizedBox(height: 12),
            Expanded(child: buttons),
          ],
        );
      }),
    );
  }

  Widget _buttonGrid(List<String> keys) {
    final rows = <List<String>>[
      for (var i = 0; i < keys.length; i += 3)
        keys.sublist(i, i + 3 > keys.length ? keys.length : i + 3),
    ];
    return Column(
      children: [
        for (final row in rows)
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final k in row)
                  Expanded(
                    child: PressButton(
                      key: Key('gamepad.btn.$k'),
                      onDown: () => _down(k),
                      onUp: () => _up(k),
                      color: AppTheme.card,
                      child: Text(
                        keyLabel(k),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 24),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
