import 'websocket_service.dart';

const String kPinChangedMessage =
    'The PIN changed since that code was shown — enter the one on your PC now';
const String kWrongPinMessage = 'Wrong PIN — check the number on your PC';
const String kLockedMessage = 'Too many wrong attempts. Try again in a minute.';
const String kRefusedMessage = 'The PC refused the connection.';

sealed class PairingOutcome {
  const PairingOutcome();
}

class PairingConnected extends PairingOutcome {
  const PairingConnected();
}

/// The user closed the PIN dialog.
class PairingCancelled extends PairingOutcome {
  const PairingCancelled();
}

/// The PC turned us away for good (locked out, or a malformed request).
class PairingRefused extends PairingOutcome {
  const PairingRefused(this.message);
  final String message;
}

/// The PC could not be reached, or the socket failed mid-handshake.
class PairingUnreachable extends PairingOutcome {
  const PairingUnreachable(this.error);
  final Object error;
}

/// Connects and, if the PC doesn't know this phone, pairs it.
///
/// The saved token is always tried first: it works without rotating the
/// PC's PIN. On `unknown_device` a [scannedPin] (from the PC's QR) is used
/// once without asking; after that, and when there is none, [askPin] is
/// called with the error to show (null on the first ask) and returns the
/// typed PIN, or null when the user cancels.
Future<PairingOutcome> connectWithPairing({
  required Future<void> Function(String? pin) attempt,
  required Future<String?> Function(String? error) askPin,
  String? scannedPin,
}) async {
  String? pin;
  var scannedUsed = false;
  var sentScanned = false;
  while (true) {
    try {
      await attempt(pin);
      return const PairingConnected();
    } on AuthException catch (e) {
      final String? error;
      switch (e.reason) {
        case 'unknown_device':
          if (scannedPin != null && !scannedUsed) {
            scannedUsed = true;
            sentScanned = true;
            pin = scannedPin;
            continue;
          }
          error = null;
        case 'bad_pin':
          error = sentScanned ? kPinChangedMessage : kWrongPinMessage;
        case 'locked':
          return const PairingRefused(kLockedMessage);
        default:
          return const PairingRefused(kRefusedMessage);
      }
      sentScanned = false;
      pin = await askPin(error);
      if (pin == null) return const PairingCancelled();
    } catch (e) {
      return PairingUnreachable(e);
    }
  }
}
