import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/models/shortcuts_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ShortcutsStore> _store([Map<String, Object> prefs = const {}]) async {
  SharedPreferences.setMockInitialValues(prefs);
  return ShortcutsStore(await SharedPreferences.getInstance());
}

Future<ShortcutsStore> _restart() async =>
    ShortcutsStore(await SharedPreferences.getInstance());

void main() {
  test('starts empty', () async {
    expect((await _store()).custom, isEmpty);
  });

  test('add persists across a restart', () async {
    final s = await _store();
    s.add(const Shortcut('Ctrl+Shift+T', ['ctrl', 'shift', 't']));
    final r = await _restart();
    expect(r.custom.single.label, 'Ctrl+Shift+T');
    expect(r.custom.single.keys, ['ctrl', 'shift', 't']);
  });

  test('remove persists', () async {
    final s = await _store();
    s.add(const Shortcut('A', ['ctrl', 'a']));
    s.add(const Shortcut('B', ['ctrl', 'b']));
    s.remove(0);
    expect((await _restart()).custom.single.label, 'B');
  });

  test('add notifies', () async {
    final s = await _store();
    var calls = 0;
    s.addListener(() => calls++);
    s.add(const Shortcut('A', ['ctrl', 'a']));
    expect(calls, 1);
  });

  for (final bad in ['not json', '{}', '[{"label":1,"keys":"x"}]']) {
    test('corrupt value $bad reads as empty', () async {
      final s = await _store({'shortcuts.custom': bad});
      expect(s.custom, isEmpty);
    });
  }

  test('a bad entry is skipped, a good one kept', () async {
    final s = await _store({
      'shortcuts.custom':
          '[{"label":"Ok","keys":["ctrl","k"]},{"label":"Bad","keys":[1]}]',
    });
    expect(s.custom.single.label, 'Ok');
  });
}
