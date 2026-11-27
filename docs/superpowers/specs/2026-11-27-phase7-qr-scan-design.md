# Phase 7: Scan the PC's QR code to connect

Amends **Phase 7** of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`; where they
disagree, this wins. The server half of the old Phase 7 (window, devices, tray, QR on Home) shipped
in `2026-11-20-server-gui-rebuild-design.md`, so this phase is phone-only.

## Context

The PC's Home page already shows a QR code holding
`rtp://<ip>:<port>?pin=<pin>&name=<url-encoded hostname>` (`gui/controller.py:qr_text`). It is
hidden while the server is stopped. On the phone, `ConnectScreen._connect` tries the saved token
first and, on `unknown_device`, loops through `showPinDialog` until it pairs, the user cancels or
the PC locks out. `WebSocketService.connect(host, port, pin:)` already pairs when given a PIN.

**Intent.** Connecting a new phone should be "point the camera at the PC" with no typing of IP,
port or PIN. No protocol or server change.

## Goals / non-goals / anti-goals

**Goals**
- A "Scan QR code" button on `ConnectScreen` opens a full-screen camera scanner.
- A valid `rtp://` code fills IP and port and connects at once: saved token first, and the QR's
  PIN if the PC doesn't know this phone. The PIN is never typed.
- Anything that isn't one of our codes shows "Not a Remote Touchpad code" and keeps scanning.

**Non-goals**: opening the app from the system camera (deep links); any server change; iOS.

**Anti-goals**
- Pairing when a saved token would have worked (it rotates the PC's PIN for no reason).
- A stale PIN dead-ending the user: `bad_pin` after a scan falls back to the normal PIN dialog.
- The app becoming unusable when the camera is denied or absent: manual entry still works, and
  the camera is declared not required, so camera-less devices can still install it.
- Popping the scanner twice when the same code is detected on several frames.

## Approaches considered

1. **In-app scanner with `mobile_scanner`** (chosen; it was the roadmap's pick). CameraX + ML Kit,
   well maintained, one widget. Costs the CAMERA permission and a few MB of APK.
2. **Register an `rtp://` deep link and let the system camera scan it.** No permission, no
   dependency, but stock camera apps often only offer "open" for http(s) links, so it is
   unreliable across phones.
3. **Google Code Scanner via Play services.** No permission, but there is no first-party Flutter
   plugin, so we would write and maintain a platform channel.

## Design

- **`lib/models/rtp_link.dart`**: `RtpLink {host, port, pin?, name?}` and
  `RtpLink.parse(String) → RtpLink?`. It trims, requires scheme `rtp`, a non-empty host without
  `:` (IPv4 or hostname), an explicit port 1–65535, and a `pin` that, when present, is exactly six
  ASCII digits. Otherwise it returns null. `name` is the decoded query value, or null.
- **`lib/services/pairing_flow.dart`**: the connect loop moves out of `ConnectScreen` into
  `connectWithPairing({attempt, askPin, scannedPin})`, which returns `connected`, `cancelled` or
  `failed(message)`. Attempt 1 uses the token. On `unknown_device` it uses `scannedPin` once if it
  has one, otherwise it asks. On `bad_pin` after the scanned PIN it asks, with "The PIN changed
  since that code was shown — enter the one on your PC now". Other cases keep today's messages.
  Pure Dart with injected callbacks, so it is unit-tested without a socket or a screen.
- **`lib/screens/qr_scan_screen.dart`**: `QrScanScreen` pops with an `RtpLink` on the first valid
  code (a `_done` guard stops a second pop). It restricts detection to QR codes. A dark overlay
  with a square cut-out and a hint line is drawn over the preview. Camera errors (permission
  denied, unsupported) show the reason with a Back button. A `scannerBuilder` parameter swaps the
  camera for a stand-in in widget tests.
- **`ConnectScreen`**: an outlined "SCAN QR CODE" button under CONNECT. On a result it stops the
  UDP scan, fills the fields and runs `_connect(scannedPin: link.pin)`.
- **Android**: `mobile_scanner` in `pubspec.yaml`; `CAMERA` permission plus
  `<uses-feature android:name="android.hardware.camera" android:required="false"/>` in the
  manifest.
- **Docs**: README (how to connect) and CLAUDE.md (client structure: the scan path and the
  pairing flow).

## Left to the builder

The exact `mobile_scanner` 7.x lifecycle wiring, the overlay's look (within `theme.dart`'s
colours), and the test stand-in's shape.
