# Remote Touchpad v2: PIN pairing, feature tabs, presentation, media, clipboard, files, new server UI

## Context

Today the app is one touchpad screen over an **unauthenticated, one-way** WebSocket. Anyone on the
LAN who knows the port can move your cursor and type. The user wants:

- **Security:** a PIN so only your phone can connect.
- **Phone app:** Chrome-style tabs. "+" opens a picker of feature types. You can view all tabs and
  close them. New tab types: **Presentation** (touchpad + Prev/Next buttons, with the cursor drawn
  as a **laser dot** on the PC), **Media control**, **Clipboard sync**, **Shortcut pad**,
  **Send file to PC** and **Numpad/Gamepad**. The touchpad and air-mouse modes become tab types too.
- **Server app:** a modern redesign, a connected/trusted devices list, minimise to system tray,
  and a QR code to connect.

User decisions (from Q&A): laser dot (not spotlight). Pair once with a random 6-digit PIN, after
which the phone is trusted by a saved token. Extras: shortcut pad, send file, numpad/gamepad.
Server UI: all four (redesign, devices, tray, QR).

**Two findings that shape everything:**
1. The protocol is one-way today. `ws_server.py` never sends anything back to the phone. PIN
   results, clipboard PC→phone and file-transfer acknowledgements all need a reply channel, so a
   two-way protocol comes first.
2. The laser pointer must be **drawn on the PC**, in a transparent, click-through, always-on-top
   overlay window driven by the Tk main thread. The phone only sends `laser on/off`.

## Delivery shape

One roadmap in **7 phases**. Each phase is shippable and testable on its own, and each ends with
the server and client tests green plus a manual hardware check.

Process (on approval):
- Commit this design to `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`.
- Work on branch `feat/tabs-and-pairing`, created off the current `main`. Leave the existing
  uncommitted CLAUDE.md, README.md and ARCHITECTURE.md edits and the `.pyc` files alone; they stay
  out of these commits.
- Write a detailed TDD plan per phase with superpowers:writing-plans just before that phase.
- Commit per phase.

**Breaking change:** old phone builds can't connect to the new server, because they never send
`hello`. This is accepted; both apps ship together.

---

## Phase 1: Two-way protocol + PIN pairing

### Wire protocol additions
The server can now send. Server→client frames are UTF-8 JSON as well.

```
S→C {"type":"challenge","nonce":<hex32>,"server_name":<str>,"proto":2}   // first frame on connect
C→S {"type":"hello","device_id":<str>,"device_name":<str>,"proof":<hex>} // proof = HMAC-SHA256(token, nonce)
C→S {"type":"pair","device_id":<str>,"device_name":<str>,"pin":"123456"}
S→C {"type":"auth_ok","token":<hex64>?}   // token only on pair
S→C {"type":"auth_fail","reason":"unknown_device"|"bad_pin"|"locked"|"revoked"}  // then close
```

- Any other packet before `auth_ok` is dropped. If no hello/pair arrives within 10 s, the server
  closes the connection.
- Brute-force guard: after 5 bad PINs from one IP, that IP is locked for 60 s.
- The PIN is compared with `hmac.compare_digest`. A fresh random PIN (`secrets`) is generated at
  server start and after every successful pairing.
- The challenge-response means a sniffed handshake can't be replayed. **Known limitation:** traffic
  stays `ws://` plaintext on the LAN (TLS is a non-goal), so keystrokes remain sniffable as they are
  today.

### Server
- **New `server/auth.py`:** `PinManager` (current PIN, regenerate, lockout table) and
  `TrustedDeviceStore` (`trusted_devices.json` next to `settings.json`, holding
  device_id → {token, name, paired_at, last_seen}). It also has `verify_hello` and `pair`. This is
  pure logic and unit-tested.
- **New `server/session.py`:** a `Session` per connection with device info, `authenticated`, and a
  thread-safe `send(dict)` that uses `loop.call_soon_threadsafe` + `ws.send`. Callers on other
  threads (clipboard watcher, GUI kick) also use it.
- **`ws_server.py` (`_handle_connection`):**
  - Send the challenge, then run the auth gate, then the existing loop.
  - Pass `session` to `parser.parse_and_execute(packet, session)`.
  - Keep the `finally` → `on_client_disconnected()` guard.
  - Add a session registry with `on_session_change` callbacks that feed the GUI, plus
    `kick(device_id)`.
- **`command_parser.py`:** handlers take `(packet, session)`. Add a `self._replies` path for
  packets that answer.
- **`gui/app.py`** (minimal, until Phase 7): show the PIN with a "new PIN" button, plus a
  "Forget all devices" button.
- **`main.py`** (headless): print the PIN to the console.
- **`broadcast.py`:** add the hostname to the beacon: `REMOTE_TOUCHPAD:<ip>:<port>:<hostname>`.
  The client parser already accepts `parts.length >= 3`, so old beacons still parse.

### Client
- **`websocket_service.dart`:**
  - Add `Stream<Map<String,dynamic>> messages` for incoming frames, which the client currently
    ignores (line 94).
  - Run the handshake inside `connect()`: wait for the challenge, then send hello with the stored
    token, or pair with the PIN. It throws `AuthException(reason)`.
  - Reconnects reuse the token. On `revoked`/`unknown_device` it stops reconnecting and emits an
    `unauthorized` status.
  - Add a `ConnStatus` enum stream. Keep `connectionState` (bool) for existing callers.
- **New `services/device_identity.dart`:** a device_id from `Random.secure` (created once, saved in
  shared_preferences) and per-server tokens keyed by `ip:port`.
- **`connect_screen.dart`:** on an `unknown_device` failure, show a 6-digit PIN dialog, then retry
  as pair. Discovered servers show the hostname.

**Tests:**
- Server: pytest for the PIN verify, lockout, HMAC hello, revoked-device handling and pre-auth drop.
- Client: a `flutter test` that spins up a local `HttpServer` + `WebSocketTransformer` fake server
  and drives the handshake.

---

## Phase 2: Tab shell on the phone

```
┌──────────────────────────────────────────┐
│ ● DESKTOP-PC    [Touchpad ×][Present ×] [+] [▦] │  ← scrollable tab strip, ▦ = all tabs
├──────────────────────────────────────────┤
│                                          │
│          active tab's body               │
│                                          │
└──────────────────────────────────────────┘
 [+] → bottom sheet grid: Touchpad · Presentation · Media · Clipboard ·
       Shortcuts · Numpad/Gamepad · Send file · Air mouse
 [▦] → Chrome-style card grid of open tabs, each with ×, tap to switch, "Close all"
```

- **New `screens/home_shell.dart`:** replaces `TouchpadScreen` as the post-connect route from
  `ConnectScreen` (`connect_screen.dart:118`). It owns the status dot and server name, sensitivity,
  and the overflow menu with Disconnect. It uses the shared `WebSocketService`.
- **New `models/tab_model.dart`:** a `TabKind` enum + `TabSpec{id, kind}` + `TabController`
  ChangeNotifier (add, close, select, reorder). Tabs persist in shared_preferences, so the app
  reopens with the same tabs. The default is one Touchpad tab. Closing the last tab opens the picker.
- **Only the active tab is built.** Inactive tabs would otherwise run 120 Hz tick timers. Tab state
  that must survive (custom shortcuts, clipboard history) lives in services/prefs, not widget state.
- **Refactor `touchpad_screen.dart`:** extract a reusable `widgets/touchpad_surface.dart`. It holds
  the Listener, recognizer, `_lastEventStamp`/`_sinceLastEvent` clock, tick timer and gesture→packet
  mapping, moved verbatim, including the epoch comment block. The Touchpad tab becomes surface +
  keyboard toggle. `GyroScreen` becomes the Air-mouse tab body; its own navigation (`pop`,
  `pushReplacement`) is removed.
- Keep `widgets/keyboard_panel.dart` as is. Use `theme.dart` for styling.

**Tests:** unit tests for the `TabController` (add, close, persist, last-tab behaviour). Existing
`gesture_recognizer_test.dart` must stay green.

---

## Phase 3: Presentation tab + laser overlay

```
┌──────────────────────────────┐
│                              │
│   touchpad surface           │  ← moves cursor/laser; tap = click
│                              │
├──────────────────────────────┤
│ [▶ Start F5] [■ Black B] [Esc]  laser ◉ │
│ ┌────────────┐ ┌────────────┐ │
│ │  ◀  PREV   │ │  NEXT  ▶   │ │  ← big buttons, haptic
│ └────────────┘ └────────────┘ │
└──────────────────────────────┘
```

**Protocol:**
- `{"type":"present","action":"next"|"prev"|"start"|"end"|"black"}` maps to the keys
  Right, Left, F5, Esc and B. Arrows work in PowerPoint, Google Slides, PDF viewers and Keynote-web.
- `{"type":"laser","on":bool}`. The tab sends `on:true` when it opens or when the toggle is turned
  on, and `false` when the tab is left or closed.

**Server:**
- `ActionExecutor` gets `present(action)` and `set_laser(on)`. It sets a thread-safe flag and calls
  a registered `on_laser_change` callback; it never touches Tk directly.
- `release_all()` also turns the laser off, so a disconnect hides the dot.
- **New `gui/laser_overlay.py`:** a small `Toplevel`.
  - Window setup: `overrideredirect`, `-topmost`, `-transparentcolor`, and
    `WS_EX_LAYERED|WS_EX_TRANSPARENT|WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE` via `SetWindowLongW`
    (click-through, no taskbar entry, never steals focus).
  - It draws a glowing red dot (concentric circles) on a Canvas.
  - A Tk `after(16)` loop reads `user32.GetCursorPos` and repositions the window. It runs on the
    Tk main thread and only polls the flag.
  - The system arrow is **not** hidden, because a crash would leave the cursor invisible system-wide.
    The dot is drawn centred on the hotspot.
  - **Verify on a high-DPI and a multi-monitor setup.** If the coordinates are off, make the process
    per-monitor DPI-aware.
- **Headless `main.py`:** no Tk, so laser is unsupported there. A logged warning is enough.

**Tests:** parser dispatch for `present`/`laser`; `release_all` clears the laser.

---

## Phase 4: Media, Shortcut pad, Numpad/Gamepad tabs

**Protocol (generalises keys):**
```
{"type":"hotkey","keys":["ctrl","shift","esc"]}     // press-and-release combo
{"type":"key_down","key":"up"} / {"type":"key_up","key":"up"}   // held keys (gamepad)
action names += media_play_pause, media_next, media_prev, media_stop
```
- Key names are validated against a **whitelist** (pyautogui `KEYBOARD_KEYS`). Unknown names are
  logged and dropped, so the parser still never raises.
- The executor tracks held keys in a set. `release_all()` releases them, which keeps the
  "held input must always be released" rule.
- The existing `_ZOOM_IDLE_TIMEOUT`-style watchdog idea applies here too: auto-release any key
  held longer than 30 s with no repeat.

**Tabs:**
- **Media:** big play/pause button, prev/next, stop, and volume −/mute/+ (existing actions). No
  now-playing title (non-goal).
- **Shortcut pad:** a grid of presets (copy, paste, cut, undo, redo, select all, save, find,
  Win+Shift+S, browser back/forward/refresh/new tab/close tab, Alt+F4, Task Manager, F1–F12).
  "+ Custom" records a combo from modifier chips and a key picker. Custom shortcuts persist in
  shared_preferences.
- **Numpad/Gamepad:** a segmented toggle between a numpad grid (0–9, . + − × ÷, Enter, Backspace,
  Tab) and a gamepad layout (D-pad + Space/Enter/Shift/Esc + WASD option). Gamepad buttons send
  `key_down` on press and `key_up` on release, and on pointer cancel.

---

## Phase 5: Clipboard sync tab

**Protocol:**
```
C→S {"type":"clipboard_set","text":<str>}       // phone → PC
C→S {"type":"clipboard_get"}                     // ask for PC clipboard
C→S {"type":"clipboard_watch","on":bool}         // auto-push PC changes while tab open
S→C {"type":"clipboard","text":<str>}
```
- **Server:**
  - New `server/clipboard.py` using `win32clipboard` (pywin32 is already a dependency). Calls run
    via `loop.run_in_executor`, so the event loop never blocks.
  - The watcher polls `GetClipboardSequenceNumber` at 2 Hz on a daemon thread, only while some
    session is watching, and pushes via `Session.send`.
  - Text only, capped at the 64 KB frame size (truncated, with a log line).
- **Client tab:**
  - "Send phone clipboard → PC" and "Get PC clipboard → phone" buttons, using Flutter's
    `Clipboard`.
  - An "Auto-receive from PC" switch.
  - A history list of the last 20 items. Tap one to copy or resend it.
  - Android 10+ only allows clipboard reads in the foreground, so phone→PC is button-driven.

---

## Phase 6: Send file to PC tab

**Protocol** (base64 in JSON with 32 KB raw chunks, so frames stay under the 64 KB `max_size`):
```
C→S {"type":"file_start","id":<str>,"name":<str>,"size":<int>}
C→S {"type":"file_chunk","id":<str>,"seq":<int>,"data":<base64>}
C→S {"type":"file_end","id":<str>}   |  {"type":"file_cancel","id":<str>}
S→C {"type":"file_ack","id":<str>,"seq":<int>}            // client keeps ≤4 chunks in flight
S→C {"type":"file_saved","id":<str>,"path":<str>} | {"type":"file_error","id":<str>,"reason":<str>}
```
- **Server:**
  - New `server/file_receiver.py`. It saves to `%USERPROFILE%\Downloads\RemoteTouchpad\`.
  - Filenames are sanitised (`os.path.basename`, reserved names and characters stripped,
    ` (1)` suffix on collision) to block path traversal.
  - It writes to a `.part` file and renames it on completion. Writes go through `run_in_executor`.
  - Limits: 2 GB per file. Partial files are deleted on cancel or disconnect, which hooks into
    `on_client_disconnected`.
  - The GUI logs "Received photo.jpg".
- **Client tab:**
  - A `file_picker` (new dependency) multi-select button and a queue with per-file progress bars
    and cancel.
  - The ack-window flow control stops Dart's `socket.add` from buffering a whole file in memory.
  - Movement packets interleave, so the touchpad in other tabs stays responsive.
- **Tests:** sanitisation (`../../x`, `CON.txt`, unicode), assembly, cancel cleanup, size limit.

---

## Phase 7: Server app redesign, devices list, tray, QR

> **Superseded (2026-11-20):** the server-app half is redesigned in PySide6 in
> `2026-11-20-server-gui-rebuild-design.md` and done before Phase 2. Phase 7 now covers only the
> phone's QR scanner. Phase 3's laser overlay becomes a Qt window rather than a Tk `Toplevel`.

```
┌ Remote Touchpad ─────────────────────────── ● Running  [ Stop ] ┐
│ ┌ Connect a phone ───────────────┐ ┌ Devices ──────────────────┐ │
│ │ ▓▓▓▓▓   192.168.1.10 : 5000 ⧉  │ │ ● Pixel 7     connected   │ │
│ │ ▓QR▓▓   PIN  482 913   [↻ new] │ │   [Disconnect] [Forget]   │ │
│ │ ▓▓▓▓▓   Scan with the app      │ │ ○ Galaxy Tab  last 2d ago │ │
│ └────────────────────────────────┘ │   [Forget]                │ │
│ ▸ Settings (port, sensitivity, auto-start, close-to-tray)        │ │
│ ▸ Activity log (collapsed by default)                            │ │
└──────────────────────────────────────────────────────────────────┘
```

- **Toolkit:** move `gui/app.py` from hand-drawn `tk.Canvas` widgets to **CustomTkinter**. This is
  my call: it gives modern rounded widgets, dark/light themes and built-in DPI scaling for little
  code, and since it is Tk-based the laser overlay and `TkLogHandler` keep working.
  - Add `customtkinter`, `qrcode` and `pystray` to `requirements.txt`.
  - `build.spec`: `collect_data_files('customtkinter')` + hiddenimports.
- **Layout:**
  - The **QR** encodes `rtp://<ip>:<port>?pin=<pin>&name=<host>` and refreshes when the PIN rotates.
  - The **devices panel** is fed by Phase 1's session-registry callbacks, using a thread-safe queue
    drained by `after()`, the same pattern as `log_handler.py`. Disconnect goes through
    `kick(device_id)` via `call_soon_threadsafe`. Forget calls `TrustedDeviceStore.remove` + kick.
  - **Tray:** `pystray` `run_detached()` with the menu Show / Start-Stop server / Quit. Closing the
    window hides it to the tray when the "close to tray" setting is on (default on). A tray
    notification shows when a new device pairs.
- **Phone:** a "Scan QR" button on `ConnectScreen` using `mobile_scanner` (new dependency, plus the
  CAMERA permission in `AndroidManifest.xml`). It parses `rtp://`, then connects and pairs in one
  step with no PIN typing.

---

## Docs to keep in sync (every phase)
Per CLAUDE.md, the protocol is documented in **three places**: `ws_server.py`, `command_parser.py`
and `websocket_service.dart`. Update all three for every new packet, and also update CLAUDE.md
(protocol block, threading model: sessions, clipboard watcher, overlay) and README.md.

## Non-goals
- TLS
- iOS
- Now-playing metadata
- PC→phone file transfer
- Spotlight mode
- Hiding the system cursor
- Multiple PCs at once from one phone

## Verification
- **Server** (each phase): `cd windows_server && python -m pytest tests/ -v`, all green, with new
  test files `test_auth.py`, `test_file_receiver.py`, `test_clipboard.py` (win32 monkeypatched) and
  extended `test_command_parser.py`.
- **Client:** `cd flutter_app && flutter analyze && flutter test`. The only failure allowed is the
  known pre-existing one in `widget_test.dart`.
- **Manual end-to-end** on a real phone + PC (`python main_gui.py`, `flutter run`):
  1. **Pairing:** a fresh install asks for the PIN, a wrong PIN ×5 locks, and a correct PIN
     connects. App restart and Wi-Fi drop both reconnect without a PIN. "Forget" in the GUI kicks
     the phone back to the PIN prompt.
  2. **Tabs:** open all 8 kinds, close some, kill the app, and the reopened app restores the tabs.
  3. **Presentation:** in PowerPoint and Google Slides, Next/Prev change slides and the red dot
     follows the cursor across monitors. Leaving the tab or killing the app removes the dot.
  4. **Media:** play/pause and next work in Spotify/YouTube. Holding a gamepad arrow then killing
     the app leaves no stuck key.
  5. **Clipboard:** both directions work, and auto-receive updates within about 1 s.
  6. **File:** send a 200 MB video; it arrives intact (compare hashes) while the touchpad stays
     usable.
  7. **Server UI:** QR scan pairs in one step, the tray works, and the packaged exe built with
     `python build.py --exe` launches.
