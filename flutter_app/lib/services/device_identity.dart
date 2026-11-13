import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `HMAC-SHA256(key = token bytes, msg = nonce bytes)` as lowercase hex.
///
/// Must match `server/auth.py:make_proof` exactly — both test suites pin the
/// same vector.
String makeProof(String tokenHex, String nonceHex) =>
    Hmac(sha256, _hexDecode(tokenHex)).convert(_hexDecode(nonceHex)).toString();

List<int> _hexDecode(String hex) => [
      for (var i = 0; i + 1 < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];

/// Who this phone is to a PC: a random id created once, a readable name, and
/// the pairing token each server issued (keyed by `host:port`).
class DeviceIdentity {
  DeviceIdentity._(this._prefs, this.deviceId, this.deviceName);

  static const _idKey = 'device_id';
  static String _tokenKey(String host, int port) => 'token:$host:$port';

  final SharedPreferences _prefs;
  final String deviceId;
  final String deviceName;

  /// Loads (or on first run creates) the identity. [deviceName] overrides the
  /// platform model name — tests pass it to avoid the platform channel.
  static Future<DeviceIdentity> load({String? deviceName}) async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_idKey);
    if (id == null || id.length != 32) {
      final rnd = Random.secure();
      id = List.generate(16, (_) => rnd.nextInt(256))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      await prefs.setString(_idKey, id);
    }
    return DeviceIdentity._(prefs, id, deviceName ?? await _platformName());
  }

  static Future<String> _platformName() async {
    try {
      if (Platform.isAndroid) {
        final info = await DeviceInfoPlugin().androidInfo;
        if (info.model.isNotEmpty) return info.model;
      }
    } catch (_) {}
    return 'Android device';
  }

  String? tokenFor(String host, int port) =>
      _prefs.getString(_tokenKey(host, port));

  Future<void> saveToken(String host, int port, String token) =>
      _prefs.setString(_tokenKey(host, port), token);

  Future<void> clearToken(String host, int port) =>
      _prefs.remove(_tokenKey(host, port));
}
