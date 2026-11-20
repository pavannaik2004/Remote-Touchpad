# Server GUI rebuild (PySide6) — design

Replaces Phase 7 of `2026-11-13-tabs-pairing-design.md` and moves it ahead of the phone-side phases.

## Intent

The Windows server window (`windows_server/gui/app.py`, 830 lines of hand-drawn Tk `Canvas`
widgets at fixed pixel sizes) breaks whenever something is added: the PIN row added in Phase 1
is clipped, the console dominates the window, and Settings is pushed off the bottom. The user
wants the UI rebuilt to look clean and resize properly, and the code structured "in a standard
way". The server-UI features already chosen in the roadmap come along: a devices list, tray, and a
QR code.

**Success:** nothing clips at any window size ≥ the minimum or at 100–200 % display scaling. The
window answers "is it running, how do I connect, who is connected" at a glance. Each page lives in
its own file, and the server never touches widgets directly.

## Decisions (made by the user)

- **Toolkit: PySide6 (Qt 6).** It has real layouts and DPI handling, a built-in system tray, and
  cross-thread signals. Rejected alternatives: CustomTkinter, which keeps Tk's layout model and
  needs pystray on its own thread, and ttk + Sun Valley theme, which is the smallest change but
  gives a basic look and also needs pystray.
- **Layout: sidebar pages.** Home, Devices, Settings and Logs. Rejected: a single dashboard,
  which is busier and is how we got here.
- **Features in scope:** a devices list (live connected state, disconnect one phone, forget one,
  forget all), minimise to tray with notifications, and a QR code on Home.

## Calls I made (user may override)

- **Theme** follows Windows light/dark (`QGuiApplication.styleHints().colorScheme()`, Qt ≥ 6.5)
  with the existing purple accent `#D0BCFF`/`#6750A4`. It uses the Fusion style plus one QSS
  stylesheet. There is no in-app theme toggle.
- **Close to tray** is on by default (a setting). Quit lives in the tray menu, and in the window
  menu when the tray is unavailable.
- **Launch with Windows → start hidden in the tray.** The Run key gets a `--minimized` argument.
- **The QR payload** is `rtp://<ip>:<port>?pin=<pin>&name=<hostname>`. Showing the PIN in a QR
  exposes nothing beyond the PIN already on screen. The phone's scanner is a later phase.
- **GUI tests** use `pytest-qt` (dev dependency only).
- **Exe size** grows by about 40–60 MB. Unused Qt modules (WebEngine, Qml, Quick, 3D, Multimedia,
  Pdf, …) are excluded in `build.spec`. Qt is LGPL and is linked dynamically, which is fine to
  bundle.
- **Old Tk code is deleted:** `gui/app.py` and `gui/log_handler.py`.

## Window

Default size 860×560, minimum 720×480, resizable. A left sidebar (icon + label) switches a
`QStackedWidget`.

```
┌──────────┬────────────────────────────────────────┐
│ ⌂ Home   │  ● Running                    [ Stop ] │
│ ▣ Devices│ ┌ Connect a phone ───────────────────┐ │
│ ⚙ Settings│ │ ▓▓▓▓▓  192.168.1.10 : 5000   [Copy]│ │
│ ≡ Logs   │ │ ▓QR▓▓  PIN  482 913       [New PIN]│ │
│          │ │ ▓▓▓▓▓  Scan with the app, or type  │ │
│          │ └────────────────────────────────────┘ │
│          │  LAN discovery on · 1 phone connected  │
└──────────┴────────────────────────────────────────┘
```

- **Home**
  - A status pill (Stopped / Starting / Running / Error) and one primary Start/Stop button.
  - A connect card: the QR, IP:port with Copy, and the PIN grouped 3+3 with New PIN.
  - A one-line footer with the discovery state and the connected-phone count. The count is a link
    to Devices.
  - While the server is stopped, the card is dimmed and the QR is hidden, because the PIN is only
    meaningful while running.
- **Devices**
  - A list of trusted devices: name, a connected dot, "Connected" or "Last seen <relative>", and
    the paired date.
  - Per row: Disconnect (connected rows only) and Forget (with confirmation).
  - A header button, Forget all (with confirmation).
  - Empty state: "No phones paired yet — scan the QR on Home."
- **Settings** (an explicit Save; invalid input is shown inline, not in a dialog)
  - Port (1024–65535).
  - Sensitivity slider 0.2–3.0, applied live.
  - Auto-start server on launch.
  - Launch with Windows.
  - Close to tray.
  - Changing the port while running offers "Restart server now".
- **Logs**
  - A read-only monospace view, colour by level, capped at 2000 lines.
  - A minimum-level filter (Debug/Info/Warning/Error) and auto-scroll unless the user has scrolled
    up.
  - Clear and Copy all buttons.
- **Tray**
  - The icon tooltip shows the status.
  - Menu: Open, Start/Stop server, Quit.
  - Double-click opens the window.
  - A notification fires when a new phone pairs, and when the server fails to start while the
    window is hidden.

## Code structure

```
windows_server/
  main_gui.py              # QApplication, single-instance guard, wires controller+window+tray
  gui/
    paths.py               # BASE_DIR, SETTINGS_FILE, TRUSTED_FILE, resource_path() (moved from app.py)
    settings_store.py      # Settings dataclass + load()/save() (moved from app.py)
    controller.py          # ServerController(QObject) — the only GUI object that touches server/
    log_bridge.py          # QtLogHandler(logging.Handler) → Qt signal (queued, thread-safe)
    theme.py               # palette + QSS, light/dark from Windows
    qr.py                  # qr_pixmap(text, size) via `qrcode`
    tray.py                # TrayIcon(QSystemTrayIcon)
    main_window.py         # QMainWindow: sidebar + QStackedWidget, close-to-tray
    pages/home.py, devices.py, settings.py, logs.py
    widgets/status_pill.py, card.py
```

**Boundary rule:** pages and the tray only call `ServerController` methods and connect to its
signals. They never import `server.*`. The controller owns `ActionExecutor`, `CommandParser`,
`WebSocketServerThread`, `BroadcastService`, `PinManager`, `TrustedDeviceStore` and
`Authenticator`, exactly as `RemoteTouchpadApp` does today.

`ServerController` API:
- **Signals:** `state_changed(str)` (`"stopped"|"starting"|"running"|"error"`),
  `pin_changed(str)`, `devices_changed()`, `device_paired(str name)`, `error(str)`.
- **Methods:** `start()`, `stop()`, `regenerate_pin()`, `devices() -> list[DeviceView]`,
  `disconnect_device(id)`, `forget_device(id)`, `forget_all()`, `set_sensitivity(float)`.
- **Properties:** `local_ip`, `port`, `pin`, `qr_text`.

**Threading:** server-thread events reach the UI only through Qt signals emitted from callbacks.
Qt queues cross-thread emissions onto the GUI thread automatically. This replaces the PIN polling
timer and the Tk `after()` log flushing.

**Server-side additions** (`server/`, unit-tested, no Qt imports):
- `PinManager(on_change=callable)` fires after every regenerate.
- `WebSocketServer(..., on_sessions_changed=callable)` fires when an authenticated session is
  added or removed. Also `disconnect_device(device_id)`, with a thread-safe wrapper on
  `WebSocketServerThread`.
- `Authenticator(on_paired=callable)` fires with the device name after a successful `pair`.
- `WebSocketServer(..., on_ready=callable)` fires once the socket is listening. The controller
  moves `starting → running` on it and `starting → error` if the server thread raises (e.g. port
  in use). Today the GUI marks itself running before the bind has happened.

**Behaviour to preserve from `app.py`:**
- The settings file location (AppData when frozen, falling back to the exe dir; the source dir
  when run from source).
- The auto-start-on-launch flow.
- Windows-startup registry toggling (`utils/windows_registry.py`).
- `release_all()` + `shutdown()` run synchronously on stop and on quit.
- The window/taskbar icon.
- Errors on server start (e.g. port in use) are shown to the user, not just logged.
- Unhandled GUI exceptions are logged rather than silently dropped.

## Non-goals

- The phone-side QR scanner (later phase).
- An in-app theme switch.
- Localisation.
- Running more than one server window: a second launch focuses the first instance via
  `QLocalServer`.
- Headless `main.py` changes beyond what the server-side additions require.

## Impact on the roadmap

- **Phase 3's laser overlay** becomes a frameless, translucent, click-through, always-on-top
  `QWidget` (`Qt.WindowTransparentForInput | Qt.WindowStaysOnTopHint | Qt.Tool`) driven by a
  `QTimer`, instead of a Tk `Toplevel`.
- **Phase 7** shrinks to the phone's QR scanner.

## Left to the builder

- Exact spacing, icons (Qt standard icons or small inline SVGs; no icon-font dependency), and
  copy text beyond what is quoted above.
- How `build.spec` excludes Qt modules.
- Test granularity, within the rule that every controller method and every page's reaction to
  controller signals is covered.
