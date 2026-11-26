/// Which keys the phone is holding down on the PC, and the packets that keep
/// the PC in step. Pure Dart: no timers, no widgets — the Gamepad body owns
/// the 500 ms heartbeat timer and sends whatever these methods return.
///
/// Keys are reference-counted, so a key held from two places (two fingers on
/// Space, or the D-pad and a button) is pressed on the first hold and
/// released only when the last one lets go.
class HeldKeys {
  final Map<String, int> _counts = {};

  bool get isEmpty => _counts.isEmpty;

  /// `key_down` when [key] goes from not held to held; otherwise nothing.
  List<Map<String, dynamic>> down(String key) {
    final n = _counts[key] ?? 0;
    _counts[key] = n + 1;
    return n == 0 ? [_packet('key_down', key)] : const [];
  }

  /// `key_up` when the last hold of [key] lets go; otherwise nothing.
  List<Map<String, dynamic>> up(String key) {
    final n = _counts[key];
    if (n == null) return const [];
    if (n > 1) {
      _counts[key] = n - 1;
      return const [];
    }
    _counts.remove(key);
    return [_packet('key_up', key)];
  }

  /// One `key_down` per held key: the PC only refreshes a key it already
  /// holds, and releases any it hasn't heard about for 1.5 s.
  List<Map<String, dynamic>> heartbeat() =>
      [for (final k in _counts.keys) _packet('key_down', k)];

  /// A `key_up` for every held key, and forget them all.
  List<Map<String, dynamic>> releaseAll() {
    final packets = [for (final k in _counts.keys) _packet('key_up', k)];
    _counts.clear();
    return packets;
  }

  static Map<String, dynamic> _packet(String type, String key) =>
      {'type': type, 'key': key};
}
