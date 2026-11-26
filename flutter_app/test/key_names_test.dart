import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/key_names.dart';
import 'package:remote_touchpad/models/shortcuts_store.dart';

import 'server_keys.dart';

void main() {
  test('every key the phone can send is one the PC accepts', () {
    final used = {
      ...modifierKeys,
      ...pickerKeys,
      for (final s in presetShortcuts) ...s.keys,
    };
    expect(used.difference(serverKeys), isEmpty);
  });

  test('combo labels', () {
    expect(comboLabel(['ctrl', 'shift', 't']), 'Ctrl+Shift+T');
    expect(comboLabel(['win', 'shift', 's']), 'Win+Shift+S');
    expect(comboLabel(['alt', 'f4']), 'Alt+F4');
  });

  test('key labels', () {
    expect(keyLabel('pgup'), 'PgUp');
    expect(keyLabel('pgdn'), 'PgDn');
    expect(keyLabel('esc'), 'Esc');
    expect(keyLabel('left'), '←');
    expect(keyLabel('space'), 'Space');
    expect(keyLabel('delete'), 'Delete');
    expect(keyLabel('/'), '/');
  });
}
