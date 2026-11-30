import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import '../theme.dart';

/// The Settings tab: every tab's preferences in one place. Each control
/// writes straight to [TabsController], which persists it; a tab built later
/// reads the new value.
class SettingsBody extends StatelessWidget {
  const SettingsBody({super.key, required this.tabs});

  final TabsController tabs;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppTheme.black,
      child: ListenableBuilder(
        listenable: tabs,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                const _Header('Pointer sensitivity'),
                _Card(children: [
                  for (final kind in TabKind.values)
                    if (kind.movesCursor)
                      SettingsSlider(
                        key: Key('settings.sensitivity.${kind.name}'),
                        icon: kind.icon,
                        label: kind.label,
                        value: tabs.sensitivity(kind),
                        min: kind.minSensitivity,
                        max: kind.maxSensitivity,
                        divisions: kind.sensitivityDivisions,
                        onChanged: (v) => tabs.setSensitivity(kind, v),
                      ),
                ]),
                const _Header('Gamepad'),
                _Card(children: gamepadSettingsTiles(tabs)),
                const _Header('Presentation'),
                _Card(children: [
                  SettingsSwitch(
                    key: const Key('settings.laser'),
                    icon: Icons.highlight,
                    label: 'Laser pointer',
                    subtitle: 'Show the red dot while the tab is open',
                    value: tabs.laserOn,
                    onChanged: tabs.setLaserOn,
                  ),
                ]),
                const _Header('Clipboard'),
                _Card(children: [
                  SettingsSwitch(
                    key: const Key('settings.clipboardAuto'),
                    icon: Icons.sync,
                    label: 'Auto-receive PC copies',
                    subtitle: 'While the Clipboard tab is open',
                    value: tabs.clipboardAutoReceive,
                    onChanged: tabs.setClipboardAutoReceive,
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The Gamepad's settings rows. Used by the Settings tab and by the sheet the
/// Gamepad's own ⚙ opens.
List<Widget> gamepadSettingsTiles(TabsController tabs) => [
      SettingsSwitch(
        key: const Key('settings.gamepad.gyro'),
        icon: Icons.screen_rotation_alt,
        label: 'Gyro mouse',
        subtitle: 'Tilt the phone to move the cursor',
        value: tabs.gamepadGyro,
        onChanged: tabs.setGamepadGyro,
      ),
      SettingsSlider(
        key: const Key('settings.gamepad.gyroSensitivity'),
        icon: Icons.speed,
        label: 'Gyro sensitivity',
        value: tabs.gamepadGyroSensitivity,
        min: TabsController.gyroSensitivityMin,
        max: TabsController.gyroSensitivityMax,
        divisions: TabsController.gyroSensitivityDivisions,
        onChanged: tabs.setGamepadGyroSensitivity,
      ),
      SettingsSwitch(
        key: const Key('settings.gamepad.invertX'),
        icon: Icons.swap_horiz,
        label: 'Invert gyro X',
        value: tabs.gamepadGyroInvertX,
        onChanged: tabs.setGamepadGyroInvertX,
      ),
      SettingsSwitch(
        key: const Key('settings.gamepad.invertY'),
        icon: Icons.swap_vert,
        label: 'Invert gyro Y',
        value: tabs.gamepadGyroInvertY,
        onChanged: tabs.setGamepadGyroInvertY,
      ),
      SettingsSwitch(
        key: const Key('settings.gamepad.haptics'),
        icon: Icons.vibration,
        label: 'Vibrate on press',
        value: tabs.gamepadHaptics,
        onChanged: tabs.setGamepadHaptics,
      ),
      SettingsSwitch(
        key: const Key('settings.gamepad.effects'),
        icon: Icons.auto_awesome,
        label: 'Touch effects',
        subtitle: 'Glow, trails and ripples under your fingers',
        value: tabs.gamepadEffects,
        onChanged: tabs.setGamepadEffects,
      ),
      _LayoutTile(tabs: tabs),
    ];

/// The Gamepad's settings as a bottom sheet, for its ⚙ button.
Future<void> showGamepadSettingsSheet(
  BuildContext context,
  TabsController tabs,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: ListenableBuilder(
        listenable: tabs,
        builder: (context, _) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 16),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Gamepad settings',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ...gamepadSettingsTiles(tabs),
          ],
        ),
      ),
    ),
  );
}

class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: Icon(icon, color: Colors.white60),
      title: Text(label, style: const TextStyle(color: Colors.white)),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!, style: const TextStyle(color: Colors.white38)),
      value: value,
      onChanged: onChanged,
    );
  }
}

class SettingsSlider extends StatelessWidget {
  const SettingsSlider({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white60),
              const SizedBox(width: 32),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
              Text(
                '${value.toStringAsFixed(1)}×',
                style: const TextStyle(color: Colors.white54),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            activeColor: Colors.blue,
            inactiveColor: AppTheme.divider,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _LayoutTile extends StatelessWidget {
  const _LayoutTile({required this.tabs});

  final TabsController tabs;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.sports_esports, color: Colors.white60),
      title: const Text('Key layout', style: TextStyle(color: Colors.white)),
      trailing: SegmentedButton<GamepadLayout>(
        segments: const [
          ButtonSegment(
            value: GamepadLayout.arrows,
            label: Text('Arrows', key: Key('settings.gamepad.layout.arrows')),
          ),
          ButtonSegment(
            value: GamepadLayout.wasd,
            label: Text('WASD', key: Key('settings.gamepad.layout.wasd')),
          ),
        ],
        selected: {tabs.gamepadLayout},
        showSelectedIcon: false,
        onSelectionChanged: (s) => tabs.setGamepadLayout(s.first),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          color: Colors.white38,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.divider),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(children: children),
    );
  }
}
