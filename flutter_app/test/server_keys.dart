/// A copy of the PC's allow-list, `windows_server/server/keys.py:KEYS`.
///
/// `windows_server/tests/test_keys.py` pins the same list against the real
/// table, so renaming a key on either side fails a test.
final Set<String> serverKeys = {
  for (final c in 'abcdefghijklmnopqrstuvwxyz'.split('')) c,
  for (var i = 0; i < 10; i++) '$i',
  for (var i = 1; i <= 12; i++) 'f$i',
  'left', 'up', 'right', 'down',
  'pgup', 'pgdn', 'end', 'home',
  'insert', 'delete', 'printscreen', 'win',
  'backspace', 'tab', 'enter', 'esc', 'space',
  'shift', 'ctrl', 'alt',
  '`', '-', '=', '[', ']', r'\', ';', "'", ',', '.', '/',
  for (var i = 0; i < 10; i++) 'num$i',
  'multiply', 'add', 'subtract', 'decimal', 'divide',
};
