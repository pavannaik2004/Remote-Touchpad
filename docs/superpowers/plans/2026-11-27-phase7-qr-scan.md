# Phase 7: QR scan to connect, Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Scanning the PC's Home-page QR code connects the phone (and pairs it on first use) without typing an IP, a port or a PIN.

**Architecture:** A pure parser (`RtpLink`) turns the scanned text into host, port, PIN and name. The connect-and-pair loop leaves `ConnectScreen` for a pure, injected-callback function (`connectWithPairing`) so the "token first, then the scanned PIN, then ask" order is unit-tested. A thin `QrScanScreen` wraps `mobile_scanner` and pops with the first valid link.

**Tech Stack:** Flutter 3.41 / Dart 3.11, `mobile_scanner` ^7.5.0 (CameraX + ML Kit), flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-27-phase7-qr-scan-design.md`

## Global Constraints

- The QR payload is fixed by the server: `rtp://<ip>:<port>?pin=<6 digits>&name=<url-encoded hostname>`. No server or protocol change.
- The saved token is always tried first. The scanned PIN is used only after `unknown_device`, and only once.
- The copy for an unrecognised code is exactly `Not a Remote Touchpad code`.
- The copy for `bad_pin` after the scanned PIN is exactly `The PIN changed since that code was shown — enter the one on your PC now`.
- The existing copy stays as it is: `Wrong PIN — check the number on your PC`, `Too many wrong attempts. Try again in a minute.` and `The PC refused the connection.`
- The manifest gets `android.permission.CAMERA` and `<uses-feature android:name="android.hardware.camera" android:required="false"/>`.
- Colours come from `lib/theme.dart` (`AppTheme.*`) or plain `Colors.*`, the same way the other screens use them.
- Leave the existing uncommitted `CLAUDE.md`/`README.md`/spec edits, `ARCHITECTURE.md`, `.pyc` and build files out of commits. In Task 4, commit only the hunks this phase adds (`git add -p`).
- Verification: `cd flutter_app && flutter analyze && flutter test`. The only failure allowed is the known one in `widget_test.dart`.

## Review Focus

- **A phone that is already paired scans the code.** The token works, so `attempt` runs once with `null` and the PIN is never sent. Pinned in Task 2.
- **A stale QR (the PIN rotated after a pair or a restart).** You get a PIN dialog with the "PIN changed" copy, not a dead end. Pinned in Task 2.
- **The same code is detected on several consecutive frames.** The screen pops exactly once. Pinned in Task 3.
- **Real-world text: a trailing newline, an upper-case `RTP://`, `%20` or non-ASCII in the name.** It still parses. Pinned in Task 1.
- **Camera permission denied.** You see the reason and a Back button, and manual entry still works. Pinned in Task 3 (`scanErrorMessage` + error view test).

---

### Task 1: `RtpLink` parser

**Files:**
- Create: `flutter_app/lib/models/rtp_link.dart`
- Test: `flutter_app/test/rtp_link_test.dart`

**Interfaces:**
- Produces: `class RtpLink { final String host; final int port; final String? pin; final String? name; const RtpLink({required this.host, required this.port, this.pin, this.name}); static RtpLink? parse(String raw); }`, with value `==`/`hashCode`.

- [ ] **Step 1: Write the failing tests** in `test/rtp_link_test.dart`:
  - `parses the server payload`: `RtpLink.parse('rtp://192.168.1.10:5000?pin=482913&name=DESK-PC')` equals `RtpLink(host: '192.168.1.10', port: 5000, pin: '482913', name: 'DESK-PC')`.
  - `trims whitespace and accepts an upper-case scheme`: `'  RTP://10.0.0.2:5001?pin=000123\n'` gives host `10.0.0.2`, port `5001`, pin `000123`.
  - `decodes the name`: `name=Pavan%27s%20PC` gives `"Pavan's PC"`, and `name=%E6%A1%8C` gives `'桌'`.
  - `pin and name are optional`: `'rtp://pc.local:5000'` gives `pin` null and `name` null.
  - `rejects other codes`. Each of these returns null: `''`, `'hello'`, `'https://192.168.1.10:5000?pin=123456'`, `'rtp://:5000?pin=123456'`, `'rtp://192.168.1.10?pin=123456'` (no port), `'rtp://192.168.1.10:0'`, `'rtp://192.168.1.10:70000'`, `'rtp://[::1]:5000'`, `'rtp://192.168.1.10:5000?pin=12345'`, `'rtp://192.168.1.10:5000?pin=1234567'`, `'rtp://192.168.1.10:5000?pin=12a456'`, `'rtp://192.168.1.10:5000?pin=١٢٣٤٥٦'` (Arabic-Indic digits).

- [ ] **Step 2: Run** `flutter test test/rtp_link_test.dart`. Expected: FAIL (the file doesn't exist).

- [ ] **Step 3: Implement `RtpLink.parse`** with `Uri.tryParse(raw.trim())`. Require `scheme == 'rtp'` (Uri lowercases it), `hasPort`, port 1–65535, and a non-empty `host` with no `:`. Check `pin` against `RegExp(r'^[0-9]{6}$')`. Use `queryParameters` for the decoding. Catch `FormatException` (bad `%` escapes) and return null.

- [ ] **Step 4: Run** `flutter test test/rtp_link_test.dart`. Expected: PASS.

- [ ] **Step 5: Commit** `feat(app): parse the PC's rtp:// QR payload`.

---

### Task 2: `connectWithPairing` loop, used by `ConnectScreen`

**Files:**
- Create: `flutter_app/lib/services/pairing_flow.dart`
- Modify: `flutter_app/lib/screens/connect_screen.dart` (`_connect`, lines 108–178)
- Test: `flutter_app/test/pairing_flow_test.dart`

**Interfaces:**
- Consumes: `AuthException(reason)` from `services/websocket_service.dart`.
- Produces:
  ```dart
  sealed class PairingOutcome {}
  class PairingConnected extends PairingOutcome {}
  class PairingCancelled extends PairingOutcome {}
  class PairingRefused extends PairingOutcome { final String message; }    // auth: locked / other
  class PairingUnreachable extends PairingOutcome { final Object error; }  // network
  Future<PairingOutcome> connectWithPairing({
    required Future<void> Function(String? pin) attempt,
    required Future<String?> Function(String? error) askPin,   // null = cancelled
    String? scannedPin,
  });
  const String kPinChangedMessage, kWrongPinMessage, kLockedMessage, kRefusedMessage;
  ```

- [ ] **Step 1: Write the failing tests** in `test/pairing_flow_test.dart`. Each test uses a scripted fake `attempt`: a queue of results, each either "ok" or an `AuthException`/`SocketException` to throw. Every pin it receives is recorded in `pins`, and every `askPin` error in `asked`.
  - `token works: one attempt, no PIN sent, never asks`: results `[ok]` and scannedPin `'482913'` give `PairingConnected`, `pins == [null]` and `asked` empty.
  - `unknown device pairs with the scanned PIN without asking`: `[unknown_device, ok]` gives `pins == [null, '482913']` and `asked` empty.
  - `stale scanned PIN asks with the changed message`: `[unknown_device, bad_pin, ok]` with askPin returning `'111222'` gives `pins == [null, '482913', '111222']` and `asked == [kPinChangedMessage]`.
  - `a wrong typed PIN after that asks with the wrong-PIN message`: `[unknown_device, bad_pin, bad_pin, ok]` gives `asked == [kPinChangedMessage, kWrongPinMessage]`.
  - `no scanned PIN asks with no error first`: `[unknown_device, ok]` without scannedPin gives `asked == [null]`.
  - `cancel returns PairingCancelled`: askPin returns null.
  - `locked returns PairingRefused(kLockedMessage)`; `bad_request returns PairingRefused(kRefusedMessage)`.
  - `network error returns PairingUnreachable with the error`: `[SocketException('x')]`.

- [ ] **Step 2: Run** `flutter test test/pairing_flow_test.dart`. Expected: FAIL.

- [ ] **Step 3: Implement `connectWithPairing`** as a loop. Keep `pin = null` and `scannedUsed = false`. On `unknown_device`: if the scanned PIN is unused, set `pin = scannedPin` and continue without asking; otherwise ask with no error. On `bad_pin`: ask with `kPinChangedMessage` if the PIN just sent was the scanned one, else `kWrongPinMessage`. The copy is in Global Constraints.

- [ ] **Step 4: Run** `flutter test test/pairing_flow_test.dart`. Expected: PASS.

- [ ] **Step 5: Rewire `ConnectScreen._connect({String? scannedPin})`.** `attempt` is `(pin) => _wsService.connect(ip, port, pin: pin)`. `askPin` does `HapticFeedback.heavyImpact()` when the error is non-null, then calls `showPinDialog(context, error:, serverName: _wsService.serverName)` (return null if `!mounted`). On `PairingConnected` run today's save-prefs → `HomeShell` code. On `PairingCancelled` call `_connectFailed(null)`. On `PairingRefused` show its message. On `PairingUnreachable` show today's `Could not connect to $ip:$port\n…` text. Behaviour without a scan doesn't change. `onPressed: _connect` becomes `onPressed: () => _connect()`.

- [ ] **Step 6: Run** `flutter analyze && flutter test`. Expected: no issues. All tests pass except the known `widget_test.dart` one.

- [ ] **Step 7: Commit** `refactor(app): move the connect-and-pair loop into a tested pairing flow`.

---

### Task 3: `QrScanScreen` with `mobile_scanner`

**Files:**
- Modify: `flutter_app/pubspec.yaml` (`flutter pub add mobile_scanner`), `flutter_app/android/app/src/main/AndroidManifest.xml`
- Create: `flutter_app/lib/screens/qr_scan_screen.dart`
- Test: `flutter_app/test/qr_scan_screen_test.dart`

**Interfaces:**
- Consumes: `RtpLink.parse` (Task 1).
- Produces:
  ```dart
  typedef ScannerBuilder = Widget Function(BuildContext context, void Function(String raw) onCode);
  class QrScanScreen extends StatefulWidget { const QrScanScreen({super.key, this.scannerBuilder}); }
  Future<RtpLink?> showQrScanner(BuildContext context, {ScannerBuilder? scannerBuilder}); // pushes the screen
  String scanErrorMessage(MobileScannerErrorCode code);
  ```

- [ ] **Step 1: Add the dependency and permissions.** Run `flutter pub add mobile_scanner` (expect ^7.5.x). Add the CAMERA permission and the not-required camera `uses-feature` (see Global Constraints) to the manifest. Read the package's README in the pub cache for the 7.x `MobileScanner`/`MobileScannerController` lifecycle and the `errorBuilder` signature before Step 3.

- [ ] **Step 2: Write the failing tests** in `test/qr_scan_screen_test.dart`. The stand-in scanner is a `Column` of `TextButton`s, each calling `onCode` with a fixed string. Open the screen from a host button that `await`s `showQrScanner` and stores the result.
  - `a valid code pops with the link`: tap the stand-in for `'rtp://192.168.1.10:5000?pin=482913&name=PC'`, pump and settle. The result is that `RtpLink`, and the screen is gone.
  - `the same code twice pops once`: call `onCode` twice synchronously in one tap handler. The host route is still there (one pop only), and the result was recorded once.
  - `a foreign code shows the hint and keeps scanning`: `onCode('https://example.com')` shows `Not a Remote Touchpad code`, the screen stays, and a later valid code still pops.
  - `Back closes with null`: tap the close button and the result is null.
  - `scanErrorMessage`: `permissionDenied` mentions `camera` and `Settings`, `unsupported` says the phone can't scan, and any other code gives a generic message containing `camera`.

- [ ] **Step 3: Implement `QrScanScreen`.**
  - A black `Scaffold` with a close `IconButton` (tooltip `Back`).
  - The scanner comes from `scannerBuilder` or, by default, `MobileScanner(controller: …(formats: [BarcodeFormat.qrCode]), onDetect: …, errorBuilder: …)`, which feeds each `barcode.rawValue` to `onCode`.
  - The error view shows `scanErrorMessage(error.errorCode)` and a `Back` button.
  - An overlay: a dark scrim with a ~240 px rounded square cut-out (`CustomPainter` with `PathFillType.evenOdd`) and the line `Point at the QR code on your PC's Remote Touchpad window`. The hint text turns `Colors.redAccent` and shows `Not a Remote Touchpad code` for 2 s after a foreign code.
  - A `_done` flag makes `onCode` a no-op after the first valid pop. Dispose the controller, and follow the README's 7.x lifecycle guidance for app pause and resume.

- [ ] **Step 4: Run** `flutter test test/qr_scan_screen_test.dart`, then `flutter analyze`. Expected: PASS, no issues.

- [ ] **Step 5: Commit** `feat(app): QR scanner screen for the PC's connect code` (pubspec.yaml, pubspec.lock, the manifest, the screen and the test).

---

### Task 4: Scan button on `ConnectScreen`, docs

**Files:**
- Modify: `flutter_app/lib/screens/connect_screen.dart`, `README.md`, `CLAUDE.md`

**Interfaces:**
- Consumes: `showQrScanner` (Task 3), `_connect({String? scannedPin})` (Task 2), `RtpLink` (Task 1).

- [ ] **Step 1: Add the button.** An `OutlinedButton.icon(icon: Icons.qr_code_scanner, label: 'SCAN QR CODE')` goes 12 px under CONNECT, and is disabled while `_connecting`. `_scanQr()` awaits `showQrScanner(context)` and returns on null or `!mounted`. Otherwise it calls `_udpService.stop()`, sets `_scanning = false`, sets the IP and port text, then `await _connect(scannedPin: link.pin)`.

- [ ] **Step 2: Update the docs.**
  - **README "First-Time Tips" / connect steps:** "Tap **Scan QR code** and point the phone at the QR on the PC's Home page; it connects and pairs without typing. Allow camera access when asked; manual IP entry still works without it."
  - **CLAUDE.md Client structure:** one paragraph on `ConnectScreen` → `QrScanScreen` (`showQrScanner`, `RtpLink.parse`, the `scannerBuilder` test seam) and `services/pairing_flow.dart:connectWithPairing`, including the token → scanned PIN once → ask order and why (a token works without rotating the PC's PIN). Also add `mobile_scanner` and the CAMERA permission.

- [ ] **Step 3: Run** `flutter analyze && flutter test`. Expected: no issues, and only the known `widget_test.dart` failure.

- [ ] **Step 4: Build** `flutter build apk --debug`. Expected: it builds, which checks that the Gradle, minSdk and plugin setup work.

- [ ] **Step 5: Commit** `feat(app): scan the PC's QR code to connect and pair`. Commit only this phase's hunks of README.md/CLAUDE.md (`git add -p`).

- [ ] **Step 6: Manual check on a phone (the user does this).** On a fresh install, scan, allow the camera, and it pairs with no typing. Scan again after "Forget" in the PC's Devices page and it pairs again. Scan a photo taken before a server restart and you get the "PIN changed" dialog. Deny the camera and you see the message plus Back, and manual entry still works.
