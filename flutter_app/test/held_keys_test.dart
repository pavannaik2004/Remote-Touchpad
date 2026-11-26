import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/held_keys.dart';

Map<String, dynamic> _down(String k) => {'type': 'key_down', 'key': k};
Map<String, dynamic> _up(String k) => {'type': 'key_up', 'key': k};

void main() {
  late HeldKeys keys;

  setUp(() => keys = HeldKeys());

  test('a key held from two places is pressed once and released last', () {
    expect(keys.down('a'), [_down('a')]);
    expect(keys.down('a'), isEmpty);
    expect(keys.up('a'), isEmpty);
    expect(keys.up('a'), [_up('a')]);
    expect(keys.isEmpty, isTrue);
  });

  test('up of an unheld key sends nothing', () {
    expect(keys.up('a'), isEmpty);
  });

  test('heartbeat re-sends key_down once per held key', () {
    keys.down('w');
    keys.down('w');
    keys.down('space');
    expect(keys.heartbeat(), [_down('w'), _down('space')]);
  });

  test('releaseAll lets go of everything', () {
    keys.down('w');
    keys.down('w');
    keys.down('space');
    expect(keys.releaseAll(), [_up('w'), _up('space')]);
    expect(keys.isEmpty, isTrue);
    expect(keys.heartbeat(), isEmpty);
    expect(keys.up('w'), isEmpty);
  });
}
