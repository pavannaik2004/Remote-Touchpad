# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Remote Touchpad turns an Android phone into a wireless touchpad/keyboard for a Windows PC over LAN.
Two independent apps in one repo, joined only by a JSON-over-WebSocket protocol:

- `windows_server/` — Python 3 + PySide6 (Qt) GUI, asyncio WebSocket server, drives the OS cursor.
- `flutter_app/` — Flutter/Dart Android client (Android only; iOS is not configured).

There is no shared codebase or codegen between them. **The protocol is the contract**, and it is
documented in three places that must be kept in sync when a packet type is added or changed:
`windows_server/server/ws_server.py`, `windows_server/server/command_parser.py`, and
`flutter_app/lib/services/websocket_service.dart`.

## Commands

### Windows server (run from `windows_server/`)

```bash
pip install -r requirements.txt
python main_gui.py                 # GUI control panel (primary entry point)
python main_gui.py --minimized     # start hidden in the tray (what the Windows sign-in entry runs)
python main.py                     # headless CLI server
python main.py --port 9090         # custom port
python build.py --exe              # PyInstaller only -> dist/RemoteTouchpad.exe
python build.py                    # PyInstaller + NSIS -> dist/RemoteTouchpadSetup.exe
build.bat / build.bat --exe / build.bat --clean   # same, with dependency checks
```

Installer builds need NSIS (`makensis`) on PATH. `build.spec` sets `uac_admin=True`, so the packaged
exe always prompts for elevation; `python main_gui.py` from source does not.

### Flutter app (run from `flutter_app/`)

```bash
flutter pub get
flutter run                        # debug on connected device
flutter test                       # all tests
flutter test test/widget_test.dart --plain-name 'App launches smoke test'   # single test
flutter analyze                    # lints (flutter_lints)
flutter build apk                  # -> build/app/outputs/flutter-apk/app-release.apk
dart run flutter_launcher_icons    # regenerate launcher icons after changing assets/icon/
```

### Docs

`docs/` holds long-form project write-ups (revision/presentation/interview notes) plus
`docs/build_pdf.py`, which renders each `.md` to a print-ready PDF via python-markdown +
Playwright-driven Chrome (`python docs/build_pdf.py`, `--list`, `--only <key>`).
`notes_authoring_guide.md` at the root describes the method those documents follow.

## Architecture

### Wire protocol

UTF-8 JSON text frames in both directions. Every connection starts with a pairing handshake
(`server/auth.py`, `ws_server._authenticate`); nothing is executed before it succeeds:

```
S→C {"type":"challenge","nonce":<hex32>,"server_name":<str>,"proto":2}
C→S {"type":"pair","device_id":<str>,"device_name":<str>,"pin":"123456"}   // first time
 or {"type":"hello","device_id":<str>,"device_name":<str>,"proof":<hex>}  // HMAC-SHA256(token, nonce)
S→C {"type":"auth_ok","token":<hex64>}      // token only after "pair"
 or {"type":"auth_fail","reason":"unknown_device"|"bad_pin"|"locked"|"bad_request"}  → close 4401
```

The first client frame must be `pair` or `hello`; anything else is `bad_request`. No frame within
10 s → close 4408. 5 wrong PINs from one IP lock it for 60 s. The PIN (6 digits) rotates on every
server start and after every successful pair. Both `make_proof` implementations (Python and Dart)
pin the same test vector — change one and the other's test fails. `unknown_device` covers both
"never paired" and "forgotten": the phone stops reconnecting and asks for the PIN.

After `auth_ok`, phone → PC:

```
{"type":"move","dx":<float>,"dy":<float>}
{"type":"click","button":"left"|"right"|"double"}
{"type":"scroll","dx":<float>,"dy":<float>}        // +dy scrolls the view up, +dx right; cancels any fling
{"type":"scroll_fling","vx":<float>,"vy":<float>}  // (0,0) cancels
{"type":"zoom","phase":"start"|"update"|"end","scale":<float>}
{"type":"key","text":<string>}
{"type":"action","name":"alt_tab"|"win_d"|"enter"|"backspace"|"volume_up"|"volume_down"|"mute"|
                        "app_prev"|"app_next"|"task_view"|"desktop_prev"|"desktop_next"}
{"type":"drag","state":"start"|"end"}
```

Scroll and fling values are in **1/120-notch units** — `mouse_event`'s `dwData` is passed raw and
unmultiplied, so sub-notch deltas give high-resolution scrolling in apps that honour them (Chrome
does; Explorer accumulates to a whole notch). Never reintroduce `pyautogui.scroll`/`hscroll`: they
call `_position()` and `_size()` on every invocation, two extra Win32 round-trips per tick inside a
120 Hz loop.

`zoom`'s `scale` is a **per-tick ratio** (distance now / distance last tick), not cumulative, so a
dropped packet cannot cause drift. The server holds Ctrl down for the whole gesture and emits wheel
notches from accumulated `log2(scale)`.

Discovery is separate: the server broadcasts `REMOTE_TOUCHPAD:<ip>:<port>:<hostname>` as a plain UDP datagram to
the LAN broadcast address every 2 s on port 5001 (`server/broadcast.py`); the client listens on the
same port (`services/udp_discovery_service.dart`) to populate its "nearby servers" list. Default
WebSocket port is 5000, overridable from the GUI settings card.

### Server threading model (the part that requires reading several files)

Three concurrent contexts, deliberately separated:

1. **Qt GUI thread** (`gui/`, PySide6). `gui/controller.py:ServerController` is the **only** GUI
   object that imports `server.*`: it constructs `ActionExecutor` → `CommandParser` →
   `WebSocketServerThread` + `BroadcastService` and starts the server on a daemon thread. Pages
   (`gui/pages/`), the tray (`gui/tray.py`) and the window only call controller methods and listen
   to its signals. Server-side events arrive as plain callbacks (`on_ready`, `on_sessions_changed`,
   `PinManager(on_change)`, `Authenticator(on_paired)`) on the server thread; each re-emits a
   private Qt signal on the controller, and because the controller lives on the GUI thread Qt
   queues those onto it — no polling, no widget touched off-thread. `gui/log_bridge.py` does the
   same for `logging`. A `generation` counter drops late callbacks from a server that was stopped,
   and a server that only becomes ready after `stop()` shuts itself down from `on_ready`.
   State goes `stopped → starting → running` only on `on_ready` (the socket is listening), or
   `→ error` if the server thread raises (e.g. port in use).
2. **Server thread** (`server/ws_server.py`) runs a private asyncio event loop.
   `WebSocketServerThread` is a thread-safe wrapper preserving the `.start()`/`.stop()` API of the
   older TCP `ConnectionManager`; `stop()` reaches into the loop via `call_soon_threadsafe`. Frame
   handling is synchronous — `CommandParser.parse_and_execute` must never block, or input stalls.
   Each connection gets a `Session` (`server/session.py`) whose `send()`/`close()` are safe from
   any thread; `WebSocketServerThread.disconnect_all()` is how the GUI kicks everyone. Only an
   **authenticated** session's disconnect calls `on_client_disconnected()` — otherwise a stranger
   could connect and drop to release a legitimate user's held drag or Ctrl.
3. **MoveLoop thread** (`server/action_executor.py`) is the latency-critical piece. `move()` and
   `scroll()` only *accumulate* deltas under a lock; `_movement_loop` drives `_tick()` at
   `config.MOVEMENT_HZ`, which drains both axes, keeps sub-pixel/sub-tick remainders across ticks,
   decays fling velocity by a friction constant, and applies input through `ctypes`
   `user32.mouse_event` (`_raw_move`, `_raw_scroll`, `_raw_hscroll`) rather than pyautogui —
   pyautogui is used only for clicks, typing and hotkeys. This decoupling is what smooths network
   jitter; do not "simplify" it by calling the OS directly from the WebSocket handler. `_tick()` is
   deliberately callable on its own so tests can drive one frame at a time —
   `ActionExecutor(start_loop=False)` builds an executor with no background thread.

### Server GUI

Sidebar pages Home (status, PIN, QR, address), Devices, Settings, Logs; a tray icon
(`gui/tray.py`); `gui/application.py:AppShell` owns quit/error/notification wiring and `run()` the
process-level pieces. Behaviour worth knowing before changing it:

- **Close hides to the tray** only when `close_to_tray` is on *and* a tray exists; otherwise it
  quits. Quit always goes through `AppShell.quit` → `controller.stop()`, which runs
  `release_all()` + `shutdown()` synchronously; `aboutToQuit` calls `stop()` again as a backstop.
- **One instance per user** (`gui/single_instance.py`, `QLocalServer` named
  `RemoteTouchpad-<USERNAME>`): a second launch asks the first to show its window and exits. On
  Windows two pipe servers can share a name, so ownership is decided by connecting first; the owner
  reads the "show" message synchronously because the notifier disconnects at once.
- **Styling lives in `gui/theme.py` only** (Fusion + one QSS, follows Windows light/dark). Don't bake
  colours into a widget's own `setStyleSheet` — they won't change when Windows switches theme. A
  selector keyed on an ancestor's property (`#card[dimmed="true"] QLabel`) needs
  `repolish(widget, recursive=True)`. Hide `QSpinBox` arrows in QSS, never with
  `setButtonSymbols(NoButtons)`: under a stylesheet that collapses the text field to 1 px.
- GUI tests use `pytest-qt` with `QT_QPA_PLATFORM=offscreen` (set in `tests/conftest.py`); the
  `make_controller` fixture wires a real server on port 0 to `FakeExecutor`/`FakeBroadcast`, so
  tests never move the mouse or broadcast on the LAN. For screenshots offscreen, set
  `QT_QPA_FONTDIR=C:/Windows/Fonts` or every glyph renders as a box.
- `utils/logger.get_logger` loggers propagate to the root logger; the stdout handler (source runs)
  and the GUI's `QtLogHandler` both sit on root. The root's own level is left alone so third-party
  DEBUG/INFO stays out.

`CommandParser` never raises: unknown packet types and bad arguments are logged and dropped, which
keeps a malformed client from killing the connection.

**Held input must always be released.** `drag_start()` presses the left mouse button and pinch-zoom
holds Ctrl down for the whole gesture, so anything that ends a session abnormally has to let go.
Three guards do that, and all three matter:

- `ws_server._handle_connection`'s `finally` calls `CommandParser.on_client_disconnected()` →
  `ActionExecutor.release_all()`, so a client that drops mid-drag or mid-pinch cannot strand the
  button or the modifier.
- `_tick()` opens with a watchdog that releases Ctrl when no `zoom update` has arrived for
  `_ZOOM_IDLE_TIMEOUT`. It must stay **outside** the `with self._move_lock:` block: `release_all()`
  takes `_zoom_lock` before `_move_lock`, so acquiring them the other way round here would invert
  the lock order.
- `zoom_end()` clears `_zoom_active` only when `keyboard.release("ctrl")` actually succeeded. On
  failure the flag stays set so the watchdog retries; a `finally` that cleared it unconditionally
  would make every retry path early-return and leave Ctrl held forever. The retry is unbounded but
  its *logging* is throttled via `_zoom_logging_suppressed`, otherwise a persistent failure floods
  the Tk log widget at 120 Hz.

### Client structure

`ConnectScreen` (manual IP entry + UDP scan) → `TouchpadScreen` or `GyroScreen`, both holding a shared
`WebSocketService`. That service owns reconnection: a `_generation` counter invalidates stale
reconnect timers and orphaned socket callbacks so a rapid connect/disconnect cycle cannot spawn
duplicate sockets.

`ConnectScreen` also has **Scan QR code** (`screens/qr_scan_screen.dart`, `showQrScanner`): a
`mobile_scanner` view that pops **once** with the first code `models/rtp_link.dart:RtpLink.parse`
accepts — the server's `rtp://<ip>:<port>?pin=<pin>&name=<host>` from `gui/controller.py:qr_text`.
`MobileScanner` is given no controller on purpose: only then does it pause and resume the camera with
the app lifecycle itself. The manifest has the CAMERA permission with the camera feature marked not
required. Tests swap the camera for a stand-in via `scannerBuilder`. Typed, discovered and scanned
connects all run `services/pairing_flow.dart:connectWithPairing`: the saved token first (it works
without rotating the PC's PIN), then on `unknown_device` the scanned PIN once, then the PIN dialog —
with "PIN changed" copy when the scanned PIN got `bad_pin`, because the PIN rotates on every server
start and every pair.

`TouchpadScreen` owns **no** gesture state. It forwards `Contact`s to
`services/gesture_recognizer.dart` and serialises the typed events that come back
(`services/gesture_events.dart`). A 120 Hz `Timer.periodic` advances a monotonic `_clock` and drives
`recognizer.tick(now)`, which both flushes accumulated movement and fires time-based transitions.

`TouchpadGestureRecognizer` is **pure Dart with injected time** — no widget imports, no `Timer`, no
`DateTime.now()`. Time arrives only via `Contact.timestamp` (from `PointerEvent.timeStamp`) and the
`tick(now)` argument. That is what makes tap, long-press and hold-to-drag timings deterministic
under test, and it is why `tick` must be driven with a monotonically increasing `Duration`.

Its core is a **mode lock**. A touch session starts undecided and resolves to exactly one mode, which
then holds until every finger lifts:

```
IDLE ─1f→ POINT → TAP | DRAG        ─3f/4f→ MULTI_UNDECIDED → SWIPE | DRAG3
     ─2f→ TWO_UNDECIDED → SCROLL | ZOOM | RIGHT_TAP
```

Two rules carry most of the weight. `_Mode.spent` means "session over, ignore everything until the
glass is clear" — without it, lifting fingers one at a time restarts recognition and the remaining
finger starts moving the cursor. And a new finger landing on an **already-resolved** session ends
that session cleanly via `_finishResolvedSession` rather than overwriting `_mode`; skipping that
orphans a `DragGesture(start)` and leaves the left mouse button held down on the PC.

### Config and settings

- `windows_server/config.py` — compile-time defaults (host, ports, `MOVEMENT_HZ`, log level).
  `_movement_loop` reads `config.MOVEMENT_HZ`, so changing it does take effect; keep it in step with
  the client's 120 Hz tick timer.
- `windows_server/settings.json` — runtime, GUI-editable (`port`, `sensitivity`, `auto_start`,
  `close_to_tray`), read/written by `gui/settings_store.py`. Location (`gui/paths.py`): the source
  dir from source; `%APPDATA%\Remote Touchpad` when frozen. Each field is validated on its own and
  falls back to its default, so a hand-edited file can't stop the app starting; unknown keys survive
  a save.
- Sensitivity is applied on **both** sides: `TouchpadScreen._sensitivity` scales deltas before send,
  `ActionExecutor.sensitivity` scales again on receive. They multiply.
- `utils/windows_registry.py` toggles auto-start via `HKCU\...\CurrentVersion\Run`.
- `windows_server/trusted_devices.json` — paired phones (`device_id` → token, name, timestamps),
  next to `settings.json` (headless `main.py`: next to the script/exe). It holds secrets and is
  git-ignored. The PIN rotates on the server thread after a pair; the GUI learns of it through
  `PinManager(on_change)` → a queued Qt signal. On the phone, `services/device_identity.dart` keeps the device id and one token
  per `host:port` in shared_preferences; `WebSocketService.sendJson` drops packets until `auth_ok`
  so the 120 Hz tick can't race a `move` ahead of `hello` on reconnect.

## Tests

- **Server** — `cd windows_server && python -m pytest tests/ -v` (35 tests). `test_action_executor.py`
  drives `_tick()` one frame at a time with the OS calls monkeypatched; `test_command_parser.py`
  dispatches packets at a recording double.
- **Client** — `cd flutter_app && flutter test test/gesture_recognizer_test.dart` (29 tests). The
  harness feeds synthetic `Contact` streams and advances an injected clock, so every timing is
  deterministic.

`flutter_app/test/widget_test.dart` **fails, and did so long before this work**: it trips
`'!timersPending'` on a pending 5-second timer — the same duration as `UdpDiscoveryService.discover`'s
default scan timeout, which `ConnectScreen` starts on launch and the test never lets elapse. A plain
`flutter test` therefore shows one failure; it is unrelated to the gesture code.

## Known stale code

Two files predate the TCP → WebSocket migration and are dead:

- `flutter_app/lib/services/tcp_service.dart` — unreferenced; the live client is `websocket_service.dart`.
- `windows_server/test_server.py` — sends newline-terminated `MOVE:30:30` / `CLICK:LEFT` commands over
  a raw TCP socket, and counts a case as passed whenever `sendall` didn't raise. Against the
  WebSocket server the TCP connect still succeeds and the frames are discarded, so it reports a full
  pass while nothing executes. Do not treat it as a regression test.

The many `windows_server/*.md` files (`IMPLEMENTATION_COMPLETE.md`, `DELIVERABLES_MANIFEST.md`, etc.)
are point-in-time build/handoff notes, not maintained specs — prefer the source and `README.md`.
