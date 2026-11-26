import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One tile on the Shortcuts tab: a label and the keys pressed together.
@immutable
class Shortcut {
  const Shortcut(this.label, this.keys);

  final String label;
  final List<String> keys;

  Map<String, dynamic> toJson() => {'label': label, 'keys': keys};

  /// Null for anything that isn't `{"label":<str>,"keys":[<str>, ...]}` with
  /// at least one key.
  static Shortcut? fromJson(Object? json) {
    if (json is! Map) return null;
    final label = json['label'];
    final keys = json['keys'];
    if (label is! String || keys is! List || keys.isEmpty) return null;
    if (keys.any((k) => k is! String)) return null;
    return Shortcut(label, List.unmodifiable(keys.cast<String>()));
  }
}

/// The built-in tiles, in display order.
const presetShortcuts = <Shortcut>[
  Shortcut('Copy', ['ctrl', 'c']),
  Shortcut('Paste', ['ctrl', 'v']),
  Shortcut('Cut', ['ctrl', 'x']),
  Shortcut('Undo', ['ctrl', 'z']),
  Shortcut('Redo', ['ctrl', 'y']),
  Shortcut('Select all', ['ctrl', 'a']),
  Shortcut('Save', ['ctrl', 's']),
  Shortcut('Find', ['ctrl', 'f']),
  Shortcut('Snip', ['win', 'shift', 's']),
  Shortcut('Back', ['alt', 'left']),
  Shortcut('Forward', ['alt', 'right']),
  Shortcut('Refresh', ['f5']),
  Shortcut('New tab', ['ctrl', 't']),
  Shortcut('Close tab', ['ctrl', 'w']),
  Shortcut('Reopen tab', ['ctrl', 'shift', 't']),
  Shortcut('Switch app', ['alt', 'tab']),
  Shortcut('Close app', ['alt', 'f4']),
  Shortcut('Task Manager', ['ctrl', 'shift', 'esc']),
  Shortcut('F1', ['f1']),
  Shortcut('F2', ['f2']),
  Shortcut('F3', ['f3']),
  Shortcut('F4', ['f4']),
  Shortcut('F5', ['f5']),
  Shortcut('F6', ['f6']),
  Shortcut('F7', ['f7']),
  Shortcut('F8', ['f8']),
  Shortcut('F9', ['f9']),
  Shortcut('F10', ['f10']),
  Shortcut('F11', ['f11']),
  Shortcut('F12', ['f12']),
];

/// The user's own shortcuts, persisted as JSON under `shortcuts.custom`.
/// A corrupt stored value reads as empty; a bad entry in an otherwise good
/// list is skipped.
class ShortcutsStore extends ChangeNotifier {
  ShortcutsStore(this._prefs) {
    final raw = _prefs.get(_key);
    if (raw is! String) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final entry in decoded) {
        final s = Shortcut.fromJson(entry);
        if (s != null) _custom.add(s);
      }
    } on FormatException {
      // Corrupt value: start empty.
    }
  }

  static const _key = 'shortcuts.custom';

  final SharedPreferences _prefs;
  final List<Shortcut> _custom = [];

  List<Shortcut> get custom => List.unmodifiable(_custom);

  void add(Shortcut s) {
    _custom.add(s);
    _changed();
  }

  void remove(int index) {
    if (index < 0 || index >= _custom.length) return;
    _custom.removeAt(index);
    _changed();
  }

  void _changed() {
    unawaited(_prefs.setString(
        _key, jsonEncode([for (final s in _custom) s.toJson()])));
    notifyListeners();
  }
}
