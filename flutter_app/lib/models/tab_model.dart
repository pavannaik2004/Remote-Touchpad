import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A kind of tab the shell can host. One tab per kind.
///
/// The enum value's `name` is the persisted key (`tabs.open`, `tabs.active`,
/// `sensitivity.<name>`): never rename a value, or saved tabs are dropped.
enum TabKind {
  touchpad(
    label: 'Touchpad',
    icon: Icons.touch_app,
    minSensitivity: 0.3,
    maxSensitivity: 3.0,
    sensitivityDivisions: 27,
    defaultSensitivity: 1.5,
  ),
  airMouse(
    label: 'Air mouse',
    icon: Icons.threed_rotation,
    minSensitivity: 0.2,
    maxSensitivity: 3.0,
    sensitivityDivisions: 28,
    defaultSensitivity: 1.5,
  ),
  presentation(
    label: 'Presentation',
    icon: Icons.slideshow,
    minSensitivity: 0.3,
    maxSensitivity: 3.0,
    sensitivityDivisions: 27,
    defaultSensitivity: 1.5,
  ),
  media(label: 'Media', icon: Icons.music_note, movesCursor: false),
  shortcuts(
    label: 'Shortcuts',
    icon: Icons.keyboard_command_key,
    movesCursor: false,
  ),
  numpad(label: 'Numpad', icon: Icons.dialpad, movesCursor: false),
  gamepad(label: 'Gamepad', icon: Icons.sports_esports, movesCursor: false),
  clipboard(
    label: 'Clipboard',
    icon: Icons.content_paste,
    movesCursor: false,
  ),
  sendFile(
    label: 'Send file',
    icon: Icons.upload_file,
    movesCursor: false,
  );

  const TabKind({
    required this.label,
    required this.icon,
    this.movesCursor = true,
    this.minSensitivity = 0.3,
    this.maxSensitivity = 3.0,
    this.sensitivityDivisions = 27,
    this.defaultSensitivity = 1.5,
  });

  final String label;
  final IconData icon;

  /// False for button-only tabs: they have no cursor, so the shell hides
  /// the ⚙ sensitivity button and the sensitivity fields go unused.
  final bool movesCursor;
  final double minSensitivity;
  final double maxSensitivity;
  final int sensitivityDivisions;
  final double defaultSensitivity;
}

/// The Gamepad tab's key layout. The value name is the persisted key
/// (`gamepad.layout`): never rename one.
enum GamepadLayout { arrows, wasd }

/// The open tabs, which one is active, and each kind's sensitivity —
/// persisted so the app reopens as it was left.
///
/// There is never an empty tab list: closing the last tab, or [closeAll],
/// leaves a single [TabKind.touchpad].
class TabsController extends ChangeNotifier {
  TabsController(this._prefs) {
    final byName = TabKind.values.asNameMap();
    for (final name in _prefs.getStringList(_openKey) ?? const <String>[]) {
      final kind = byName[name];
      if (kind != null && !_tabs.contains(kind)) _tabs.add(kind);
    }
    if (_tabs.isEmpty) _tabs.add(_default);
    final stored = byName[_prefs.getString(_activeKey)];
    _active = stored != null && _tabs.contains(stored) ? stored : _tabs.first;
  }

  static const _openKey = 'tabs.open';
  static const _activeKey = 'tabs.active';
  static const _laserKey = 'presentation.laser';
  static const _gamepadLayoutKey = 'gamepad.layout';
  static const _clipboardAutoKey = 'clipboard.auto';
  static const _default = TabKind.touchpad;
  static String _sensitivityKey(TabKind kind) => 'sensitivity.${kind.name}';

  final SharedPreferences _prefs;
  final List<TabKind> _tabs = [];
  late TabKind _active;

  List<TabKind> get tabs => List.unmodifiable(_tabs);
  TabKind get active => _active;

  /// Kinds not open yet, in enum order — what "New tab" offers.
  List<TabKind> get available =>
      TabKind.values.where((k) => !_tabs.contains(k)).toList();

  /// Opens [kind] if it isn't open, and makes it active.
  void open(TabKind kind) {
    if (_tabs.contains(kind) && _active == kind) return;
    if (!_tabs.contains(kind)) _tabs.add(kind);
    _active = kind;
    _changed();
  }

  void select(TabKind kind) {
    if (!_tabs.contains(kind) || _active == kind) return;
    _active = kind;
    _changed();
  }

  void close(TabKind kind) {
    final index = _tabs.indexOf(kind);
    if (index < 0) return;
    _tabs.removeAt(index);
    if (_tabs.isEmpty) {
      _tabs.add(_default);
      _active = _default;
    } else if (_active == kind) {
      _active = _tabs[index < _tabs.length ? index : _tabs.length - 1];
    }
    _changed();
  }

  void closeAll() {
    if (_tabs.length == 1 && _tabs.first == _default && _active == _default) {
      return;
    }
    _tabs
      ..clear()
      ..add(_default);
    _active = _default;
    _changed();
  }

  /// The stored sensitivity for [kind], clamped to its slider range — a
  /// hand-edited or out-of-range value would otherwise trip `Slider`'s
  /// assert and crash the settings sheet.
  double sensitivity(TabKind kind) =>
      (_prefs.getDouble(_sensitivityKey(kind)) ?? kind.defaultSensitivity)
          .clamp(kind.minSensitivity, kind.maxSensitivity);

  void setSensitivity(TabKind kind, double value) {
    final clamped = value.clamp(kind.minSensitivity, kind.maxSensitivity);
    if (clamped == sensitivity(kind)) return;
    unawaited(_prefs.setDouble(_sensitivityKey(kind), clamped));
    notifyListeners();
  }

  /// Whether the Presentation tab's laser is on. Defaults to on; a stored
  /// value that isn't a bool (hand-edited, older build) reads as on rather
  /// than throwing.
  bool get laserOn {
    final v = _prefs.get(_laserKey);
    return v is bool ? v : true;
  }

  void setLaserOn(bool on) {
    if (on == laserOn) return;
    unawaited(_prefs.setBool(_laserKey, on));
    notifyListeners();
  }

  /// The Gamepad tab's layout. Defaults to arrows; a stored value that isn't
  /// a known layout name reads as arrows rather than throwing.
  GamepadLayout get gamepadLayout {
    final v = _prefs.get(_gamepadLayoutKey);
    return (v is String ? GamepadLayout.values.asNameMap()[v] : null) ??
        GamepadLayout.arrows;
  }

  void setGamepadLayout(GamepadLayout layout) {
    if (layout == gamepadLayout) return;
    unawaited(_prefs.setString(_gamepadLayoutKey, layout.name));
    notifyListeners();
  }

  /// Whether the Clipboard tab pushes every PC copy to the phone. Defaults
  /// to on (opening the tab is the opt-in); a non-bool reads as on.
  bool get clipboardAutoReceive {
    final v = _prefs.get(_clipboardAutoKey);
    return v is bool ? v : true;
  }

  void setClipboardAutoReceive(bool on) {
    if (on == clipboardAutoReceive) return;
    unawaited(_prefs.setBool(_clipboardAutoKey, on));
    notifyListeners();
  }

  void _changed() {
    unawaited(_prefs.setStringList(_openKey, [for (final k in _tabs) k.name]));
    unawaited(_prefs.setString(_activeKey, _active.name));
    notifyListeners();
  }
}
