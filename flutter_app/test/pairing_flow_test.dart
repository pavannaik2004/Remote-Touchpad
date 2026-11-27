import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/pairing_flow.dart';
import 'package:remote_touchpad/services/websocket_service.dart';

/// One scripted result per connect attempt: null succeeds, anything else is
/// thrown.
class _Script {
  _Script(this.results, {this.typed = const []});

  final List<Object?> results;
  final List<String?> typed;
  final List<String?> pins = [];
  final List<String?> asked = [];
  int _typedIndex = 0;

  Future<void> attempt(String? pin) async {
    pins.add(pin);
    final r = results[pins.length - 1];
    if (r != null) throw r;
  }

  Future<String?> askPin(String? error) async {
    asked.add(error);
    return _typedIndex < typed.length ? typed[_typedIndex++] : null;
  }

  Future<PairingOutcome> run({String? scannedPin}) => connectWithPairing(
    attempt: attempt,
    askPin: askPin,
    scannedPin: scannedPin,
  );
}

const _unknown = AuthException('unknown_device');
const _badPin = AuthException('bad_pin');

void main() {
  test('token works: one attempt, no PIN sent, never asks', () async {
    final s = _Script([null]);
    expect(await s.run(scannedPin: '482913'), isA<PairingConnected>());
    expect(s.pins, [null]);
    expect(s.asked, isEmpty);
  });

  test('unknown device pairs with the scanned PIN without asking', () async {
    final s = _Script([_unknown, null]);
    expect(await s.run(scannedPin: '482913'), isA<PairingConnected>());
    expect(s.pins, [null, '482913']);
    expect(s.asked, isEmpty);
  });

  test('stale scanned PIN asks with the changed message', () async {
    final s = _Script([_unknown, _badPin, null], typed: ['111222']);
    expect(await s.run(scannedPin: '482913'), isA<PairingConnected>());
    expect(s.pins, [null, '482913', '111222']);
    expect(s.asked, [kPinChangedMessage]);
  });

  test(
    'a wrong typed PIN after that asks with the wrong-PIN message',
    () async {
      final s = _Script(
        [_unknown, _badPin, _badPin, null],
        typed: ['111222', '333444'],
      );
      expect(await s.run(scannedPin: '482913'), isA<PairingConnected>());
      expect(s.pins, [null, '482913', '111222', '333444']);
      expect(s.asked, [kPinChangedMessage, kWrongPinMessage]);
    },
  );

  test('no scanned PIN asks with no error first', () async {
    final s = _Script([_unknown, null], typed: ['123456']);
    expect(await s.run(), isA<PairingConnected>());
    expect(s.pins, [null, '123456']);
    expect(s.asked, [null]);
  });

  test('cancel returns PairingCancelled', () async {
    final s = _Script([_unknown]);
    expect(await s.run(), isA<PairingCancelled>());
    expect(s.asked, [null]);
  });

  test('locked returns PairingRefused with the locked message', () async {
    final s = _Script([_unknown, const AuthException('locked')]);
    final out = await s.run(scannedPin: '482913');
    expect(out, isA<PairingRefused>());
    expect((out as PairingRefused).message, kLockedMessage);
  });

  test('bad_request returns PairingRefused with the refused message', () async {
    final s = _Script([const AuthException('bad_request')]);
    final out = await s.run();
    expect((out as PairingRefused).message, kRefusedMessage);
  });

  test('network error returns PairingUnreachable with the error', () async {
    const err = SocketException('x');
    final s = _Script([err]);
    final out = await s.run(scannedPin: '482913');
    expect(out, isA<PairingUnreachable>());
    expect((out as PairingUnreachable).error, same(err));
    expect(s.asked, isEmpty);
  });
}
