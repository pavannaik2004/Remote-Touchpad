/// Key names the phone sends in `hotkey` / `key_down` / `key_up` packets.
///
/// Every name must be in the PC's allow-list, `windows_server/server/keys.py`
/// (`test/key_names_test.dart` checks against a pinned copy). Names are
/// canonical and lowercase: one per physical key, no aliases.
library;

/// Modifier chips in the custom-shortcut sheet, in combo order.
const modifierKeys = ['ctrl', 'shift', 'alt', 'win'];

/// Keys offered by the custom-shortcut key picker.
const pickerKeys = <String>[
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', //
  'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
  'f1', 'f2', 'f3', 'f4', 'f5', 'f6', 'f7', 'f8', 'f9', 'f10', 'f11', 'f12',
  'up', 'down', 'left', 'right',
  'home', 'end', 'pgup', 'pgdn', 'insert', 'delete',
  'esc', 'tab', 'enter', 'space', 'backspace',
  '`', '-', '=', '[', ']', r'\', ';', "'", ',', '.', '/',
];

const _labels = {
  'ctrl': 'Ctrl',
  'shift': 'Shift',
  'alt': 'Alt',
  'win': 'Win',
  'up': '↑',
  'down': '↓',
  'left': '←',
  'right': '→',
  'pgup': 'PgUp',
  'pgdn': 'PgDn',
  'esc': 'Esc',
  'space': 'Space',
};

/// What a key is called on screen: `pgup` → `PgUp`, `f5` → `F5`, `a` → `A`.
String keyLabel(String name) {
  final fixed = _labels[name];
  if (fixed != null) return fixed;
  if (name.length == 1) return name.toUpperCase();
  if (RegExp(r'^f\d+$').hasMatch(name)) return name.toUpperCase();
  return name[0].toUpperCase() + name.substring(1);
}

/// `['ctrl','shift','t']` → `Ctrl+Shift+T`.
String comboLabel(List<String> keys) => keys.map(keyLabel).join('+');
