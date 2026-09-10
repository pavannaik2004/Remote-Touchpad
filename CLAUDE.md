# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Remote Touchpad turns an Android phone into a wireless touchpad/keyboard for a Windows PC over LAN.
Two independent apps in one repo, joined only by a JSON-over-WebSocket protocol:

- `windows_server/` — Python 3 + Tkinter GUI, asyncio WebSocket server, drives the OS cursor.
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

UTF-8 JSON text frames, phone → PC only (the server never replies on the WebSocket):

```
{"type":"move","dx":<float>,"dy":<float>}
{"type":"click","button":"left"|"right"|"double"}
{"type":"scroll","value":<float>}                  // positive = up; cancels any fling
{"type":"scroll_fling","velocity":<float>}         // 0.0 cancels
{"type":"key","text":<string>}
{"type":"action","name":"alt_tab"|"win_d"|"enter"|"backspace"|"volume_up"|"volume_down"|"mute"}
{"type":"drag","state":"start"|"end"}
```

Discovery is separate: the server broadcasts `REMOTE_TOUCHPAD:<ip>:<port>` as a plain UDP datagram to
the LAN broadcast address every 2 s on port 5001 (`server/broadcast.py`); the client listens on the
same port (`services/udp_discovery_service.dart`) to populate its "nearby servers" list. Default
WebSocket port is 5000, overridable from the GUI settings card.

### Server threading model (the part that requires reading several files)

Three concurrent contexts, deliberately separated:

1. **Tk main thread** (`gui/app.py`) owns the UI, the settings file, and the server lifecycle. It
   constructs `ActionExecutor` → `CommandParser` → `WebSocketServerThread` + `BroadcastService` and
   starts the server on a daemon thread. `gui/log_handler.py` funnels `logging` records back into the
   Tk text widget with batched flushes, so log emission from other threads never touches Tk directly.
2. **Server thread** (`server/ws_server.py`) runs a private asyncio event loop.
   `WebSocketServerThread` is a thread-safe wrapper preserving the `.start()`/`.stop()` API of the
   older TCP `ConnectionManager`; `stop()` reaches into the loop via `call_soon_threadsafe`. Frame
   handling is synchronous — `CommandParser.parse_and_execute` must never block, or input stalls.
3. **MoveLoop thread** (`server/action_executor.py`) is the latency-critical piece. `move()` and
   `scroll()` only *accumulate* deltas under a lock; a 120 Hz daemon loop drains them, keeps
   sub-pixel/sub-tick remainders across ticks, decays fling velocity by a friction constant, and
   applies movement through `ctypes` `user32.mouse_event` rather than pyautogui (pyautogui is used
   only for clicks, scroll, and typing). This decoupling is what smooths network jitter — do not
   "simplify" it by calling the OS directly from the WebSocket handler.

`CommandParser` never raises: unknown packet types and bad arguments are logged and dropped, which
keeps a malformed client from killing the connection.

### Client structure

`ConnectScreen` (manual IP entry + UDP scan) → `TouchpadScreen` or `GyroScreen`, both holding a shared
`WebSocketService`. That service owns reconnection: a `_generation` counter invalidates stale
reconnect timers and orphaned socket callbacks so a rapid connect/disconnect cycle cannot spawn
duplicate sockets. `TouchpadScreen` batches pointer deltas into a `Timer.periodic` at 120 Hz and sends
one `move` packet per tick — matching the server's `MOVEMENT_HZ`.

### Config and settings

- `windows_server/config.py` — compile-time defaults (host, ports, `MOVEMENT_HZ`, log level).
  `MOVEMENT_HZ` is documented as the pair of the client's 120 Hz timer, but `ActionExecutor`
  hardcodes `1.0 / 120` in its loop; changing `MOVEMENT_HZ` alone has no effect.
- `windows_server/settings.json` — runtime, GUI-editable (`port`, `sensitivity`, `auto_start`),
  written next to the executable/source by `gui/app.py`.
- Sensitivity is applied on **both** sides: `TouchpadScreen._sensitivity` scales deltas before send,
  `ActionExecutor.sensitivity` scales again on receive. They multiply.
- `utils/windows_registry.py` toggles auto-start via `HKCU\...\CurrentVersion\Run`.

## Known stale code

Two files predate the TCP → WebSocket migration and are dead:

- `flutter_app/lib/services/tcp_service.dart` — unreferenced; the live client is `websocket_service.dart`.
- `windows_server/test_server.py` — sends newline-terminated `MOVE:30:30` / `CLICK:LEFT` commands over
  a raw TCP socket, and counts a case as passed whenever `sendall` didn't raise. Against the
  WebSocket server the TCP connect still succeeds and the frames are discarded, so it reports a full
  pass while nothing executes. Do not treat it as a regression test.

The many `windows_server/*.md` files (`IMPLEMENTATION_COMPLETE.md`, `DELIVERABLES_MANIFEST.md`, etc.)
are point-in-time build/handoff notes, not maintained specs — prefer the source and `README.md`.
