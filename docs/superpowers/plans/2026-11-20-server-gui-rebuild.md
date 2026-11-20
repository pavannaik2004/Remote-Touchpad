# Server GUI Rebuild (PySide6) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the hand-drawn Tk server window with a PySide6 app: sidebar pages (Home, Devices, Settings, Logs), system tray, and QR code, with a controller as the only GUI object that touches `server/`.

**Architecture:** `ServerController(QObject)` owns the server chain (executor, parser, WS thread, broadcast, auth) and turns server-thread callbacks into Qt signals; Qt queues cross-thread emissions onto the GUI thread. Pages and the tray only call controller methods and listen to its signals. `main_gui.py` wires app, single-instance guard, theme, window and tray.

**Tech Stack:** Python 3.12, PySide6 6.12, qrcode 8.x, pytest + pytest-qt 4.5, websockets 16.

**Spec:** `docs/superpowers/specs/2026-11-20-server-gui-rebuild-design.md`

## Global Constraints

- Pages, widgets and tray never import `server.*`; only `gui/controller.py` does.
- Window default 860×560, minimum 720×480. Sidebar order: Home, Devices, Settings, Logs.
- States: `"stopped" | "starting" | "running" | "error"`. `running` only after the socket is listening (`on_ready`).
- QR text: `rtp://<ip>:<port>?pin=<pin>&name=<url-quoted hostname>`.
- Accent: `#D0BCFF` (dark), `#6750A4` (light). Fusion style + one QSS. Theme follows Windows (`QGuiApplication.styleHints().colorScheme()`).
- Settings keys: `port` (int, 1024–65535, default 5000), `sensitivity` (float 0.2–3.0, default 1.0), `auto_start` (bool, default False), `close_to_tray` (bool, default True). Unknown keys in an existing file are preserved on save.
- Logs view caps at 2000 lines.
- Stop and quit always call `executor.release_all()` then `executor.shutdown()` synchronously.
- Launch-with-Windows registry value carries `--minimized`; with it, the app starts hidden in the tray.
- Copy text that the spec fixes: Devices empty state `No phones paired yet — scan the QR on Home.`
- No GUI test may open a modal dialog for real: tests monkeypatch `QMessageBox.question` / `QMessageBox.critical`.
- Run GUI tests with `QT_QPA_PLATFORM=offscreen` (set in `tests/conftest.py`).

## Review Focus

1. **Port already in use** → state goes `starting → error`, Start button re-enabled, error shown (dialog if visible, tray notification if hidden). Test in Task 3 (`test_start_port_in_use_goes_to_error`).
2. **Quit while a phone holds a drag/Ctrl** → `release_all` runs before exit. Test in Task 3 (`test_stop_releases_inputs`) and Task 8 (`test_quit_stops_controller`).
3. **Corrupt or partial `settings.json`** (bad JSON, `"port": "abc"`, missing keys) → defaults used for bad fields, app starts. Test in Task 2.
4. **Second launch while hidden in tray** → first instance shows its window, second exits. Test in Task 8.
5. **Tray unavailable** (no system tray) → closing the window quits instead of vanishing. Test in Task 8 (`test_close_quits_when_tray_unavailable`).

---

### Task 1: Server-side hooks

**Files:**
- Modify: `windows_server/server/auth.py` (`PinManager.__init__`, `regenerate`; `Authenticator.__init__`, pair branch)
- Modify: `windows_server/server/ws_server.py` (`WebSocketServer.__init__`, `start`, `_handle_connection`; new `disconnect_device`; `WebSocketServerThread`)
- Test: `windows_server/tests/test_auth.py`, `windows_server/tests/test_ws_server.py`

**Interfaces:**
- Produces:
  - `PinManager(clock=time.monotonic, on_change: Callable[[str], None] | None = None)`. `on_change(new_pin)` fires after every `regenerate()`, not at construction.
  - `Authenticator(store, pins, on_paired: Callable[[str, str], None] | None = None)`. `on_paired(device_id, device_name)` fires after a successful pair.
  - `WebSocketServer(parser, auth, host, port, server_name=None, on_ready: Callable[[int], None] | None = None, on_sessions_changed: Callable[[], None] | None = None)`. `on_ready(bound_port)` fires once listening. `on_sessions_changed()` fires after an authenticated session is added and after it is removed. `connected_device_ids() -> set[str]`. `disconnect_device(device_id: str) -> None` (loop thread).
  - `WebSocketServerThread(...same kwargs...)` forwards them, plus thread-safe `disconnect_device(device_id)` and `connected_device_ids() -> set[str]` (snapshot; safe to read from any thread).
  - Callbacks must never be able to break the server: exceptions inside them are logged and swallowed.

- [ ] **Step 1: Write failing tests.**
  - `test_auth.py`:
    - `test_pin_on_change_fires_on_regenerate`: list-append callback; constructing doesn't fire; `regenerate()` fires once with the new pin.
    - `test_on_paired_fires_with_id_and_name`
    - `test_on_paired_not_fired_on_bad_pin`
    - `test_raising_callback_does_not_break_pair` (`on_paired` raises → pair still returns ok).
  - `test_ws_server.py` (extend `run_with_server` to pass kwargs through):
    - `test_on_ready_reports_bound_port`: equals the port the test connects to.
    - `test_sessions_changed_on_auth_and_disconnect`: ≥1 call after pair; another after close; `connected_device_ids()` goes `{"d1"}` → `set()`.
    - `test_unauthenticated_connection_does_not_fire_sessions_changed`
    - `test_disconnect_device_closes_only_that_device`: pair d1 and d2; disconnect d1 → d1's recv raises `ConnectionClosed`; d2 still receives the next frame the server sends via its session.
- [ ] **Step 2: Run** `python -m pytest tests/test_auth.py tests/test_ws_server.py -q`. Expected: the new tests FAIL (unexpected kwarg).
- [ ] **Step 3: Implement** per Interfaces.
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(server): ready/session/pin/pair callbacks and per-device disconnect`

---

### Task 2: Dependencies and GUI foundation (paths, settings, QR, startup command)

**Files:**
- Modify: `windows_server/requirements.txt` (add `PySide6>=6.8,<7`, `qrcode>=8.0`); `windows_server/requirements-dev.txt` (add `pytest-qt>=4.4`)
- Create: `windows_server/gui/paths.py`, `windows_server/gui/settings_store.py`, `windows_server/gui/qr.py`, `windows_server/tests/conftest.py`
- Modify: `windows_server/utils/windows_registry.py` (`startup_command`, `enable_startup`)
- Test: `windows_server/tests/test_gui_foundation.py`

**Interfaces:**
- Produces:
  - `gui/paths.py`: `BASE_DIR: str`, `SETTINGS_FILE`, `TRUSTED_FILE`, `resource_path(name: str) -> str`. Same location rules as `gui/app.py` today: frozen → `%APPDATA%\Remote Touchpad`, falling back to the exe dir; source → `windows_server/`. `resource_path` uses `sys._MEIPASS` when frozen.
  - `gui/settings_store.py`: `@dataclass Settings(port=5000, sensitivity=1.0, auto_start=False, close_to_tray=True)`, `load_settings(path) -> Settings`, `save_settings(settings, path) -> None`. Bad or missing fields fall back to defaults and out-of-range values are clamped. Save merges into the existing JSON so unknown keys survive, writes to a temp file and then `os.replace`.
  - `gui/qr.py`: `qr_pixmap(text: str, size: int) -> QPixmap`, square `size`×`size`, via `qrcode` → PIL → `QImage`.
  - `utils/windows_registry.py`: `startup_command() -> str`. Frozen: `"<exe>" --minimized`. Source: `"<pythonw.exe beside sys.executable>" "<abs path to main_gui.py>" --minimized`. `enable_startup()` writes it.
  - `tests/conftest.py`: sets `os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")` before any Qt import.

- [ ] **Step 1:** `pip install -r requirements-dev.txt`. Expected: PySide6, qrcode and pytest-qt install.
- [ ] **Step 2: Write failing tests** in `test_gui_foundation.py`:
  - `test_settings_defaults_when_missing`: nonexistent path → `Settings()`.
  - `test_settings_bad_json_gives_defaults`
  - `test_settings_bad_fields_fall_back_individually`: `{"port":"abc","sensitivity":9,"auto_start":true}` → `port == 5000`, `sensitivity == 3.0`, `auto_start is True`.
  - `test_settings_port_out_of_range_defaults`: 80 → 5000.
  - `test_save_preserves_unknown_keys`: the file has `{"port":5000,"extra":1}`; saving `Settings(port=6000)` keeps `extra`.
  - `test_qr_pixmap_is_square(qtbot)`: `qr_pixmap("rtp://1.2.3.4:5000?pin=123456&name=PC", 180)` is non-null and 180×180.
  - `test_startup_command_has_minimized_flag`: ends with `--minimized`; the first token is quoted.
- [ ] **Step 3: Run** `python -m pytest tests/test_gui_foundation.py -q`. Expected: FAIL (modules missing).
- [ ] **Step 4: Implement** per Interfaces.
- [ ] **Step 5: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(gui): paths, typed settings store, QR pixmap, startup command`

---

### Task 3: `ServerController`

**Files:**
- Create: `windows_server/gui/controller.py`
- Test: `windows_server/tests/test_controller.py`

**Interfaces:**
- Consumes: Task 1 callbacks/methods; Task 2 `Settings`.
- Produces:
  - `@dataclass DeviceView(id: str, name: str, connected: bool, paired_at: str, last_seen: str)`
  - `class ServerController(QObject)`:
    - `__init__(settings: Settings, trusted_path: str, executor_factory: Callable[[], Any] = ActionExecutor, host: str = config.HOST, parent=None)`
    - Signals: `state_changed(str)`, `pin_changed(str)`, `devices_changed()`, `device_paired(str)` (name), `error(str)`
    - Properties: `state`, `local_ip`, `port` (bound port while running, else `settings.port`), `pin`, `qr_text`, `hostname`, `settings`
    - Methods: `start()`, `stop()`, `regenerate_pin()`, `devices() -> list[DeviceView]` (trusted devices, connected first, then by `last_seen` desc), `connected_count() -> int`, `disconnect_device(id)`, `forget_device(id)` (store remove + disconnect), `forget_all()`, `set_sensitivity(v: float)` (also live on the executor), `apply_settings(new: Settings) -> bool` (stores and returns True when the port changed while running)
  - Internal: the server-thread callbacks emit private signals (`_ready = Signal(int)`, `_failed = Signal(str)`, `_sessions = Signal()`, `_paired = Signal(str)`) connected to slots, so all public signals are emitted on the GUI thread. Use `AutoConnection`, the default.
  - `start()`:
    - Ignored unless stopped or error.
    - Regenerates the PIN.
    - Builds executor (with sensitivity), parser and thread with all callbacks.
    - State `starting`, then runs `thread.start()` on a daemon thread. An exception there emits `_failed`.
    - `_ready(port)` → starts `BroadcastService(local_ip, port)`, then state `running`.
    - `_failed(msg)` → cleanup, state `error`, `error(msg)`.
  - `stop()`: thread `stop()`, broadcast `stop()`, `release_all()` + `shutdown()` on the executor, state `stopped`, `devices_changed()`.

- [ ] **Step 1: Write failing tests** (`qtbot`; settings `port=0` and `host="127.0.0.1"`; `executor_factory=FakeExecutor` from `tests/fakes.py`; trusted store in `tmp_path`). Pair from a `websockets.sync.client.connect` client in the test thread.
  - `test_start_reaches_running_and_port_is_bound`: `waitSignal(state_changed)` until `state == "running"`; `port > 0`.
  - `test_qr_text_format`: matches `^rtp://.+:\d+\?pin=\d{6}&name=.+$` and contains the current pin.
  - `test_start_regenerates_pin_and_emits`
  - `test_start_port_in_use_goes_to_error`: bind a socket to a port first, set `settings.port` to it, `start()` → `error` signal, `state == "error"`; `start()` is allowed again afterwards.
  - `test_pair_emits_device_paired_and_devices_changed`: name `"Pixel"`; `devices()[0].connected is True`; `connected_count() == 1`.
  - `test_forget_device_disconnects_and_removes`: after `forget_device("d1")` the client socket closes; `devices() == []`.
  - `test_forget_all_clears_store`
  - `test_stop_releases_inputs`: FakeExecutor records `release_all` then `shutdown`; `state == "stopped"`.
  - `test_apply_settings_reports_restart_needed`: running + different port → True; same port → False; stopped → False.
  - `test_set_sensitivity_live`: `executor.sensitivity == 2.0`. (FakeExecutor must accept attribute assignment; it does, since it's a plain object.)
- [ ] **Step 2: Run** `python -m pytest tests/test_controller.py -q`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement** `gui/controller.py`.
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(gui): ServerController bridging server events to Qt signals`

---

### Task 4: Theme, shared widgets, main window shell, Home page

**Files:**
- Create: `windows_server/gui/theme.py`, `gui/widgets/__init__.py`, `gui/widgets/status_pill.py`, `gui/widgets/card.py`, `gui/pages/__init__.py`, `gui/pages/home.py`, `gui/main_window.py`
- Test: `windows_server/tests/test_gui_home.py`

**Interfaces:**
- Consumes: `ServerController` (Task 3), `qr_pixmap` (Task 2).
- Produces:
  - `theme.apply_theme(app: QApplication) -> str` returns `"dark"` or `"light"`. It sets Fusion, the palette and the QSS. Re-applies on `styleHints().colorSchemeChanged`.
  - `StatusPill(QLabel).set_state(state: str)`: text `Stopped`/`Starting…`/`Running`/`Error`. The dynamic property `state` drives the QSS colour.
  - `Card(QFrame)`: objectName `card`, rounded, padded, with a `QVBoxLayout` exposed as `.body`.
  - `HomePage(controller)` objectNames:
    - `statusPill`, `startStopButton` (text `Start server`/`Stop server`, disabled while `starting`)
    - `addressLabel` (`"<ip> : <port>"`), `copyButton` (puts `"<ip>:<port>"` on the clipboard)
    - `pinLabel` (`"482 913"`), `newPinButton`
    - `qrLabel` (visible only while running, 180 px)
    - `footerLabel`: `LAN discovery on · <n> phone(s) connected` while running, `Server stopped` otherwise. The phone count is a link (`<a href="devices">`) and emits `HomePage.open_devices()`.
  - `MainWindow(controller, settings_saver: Callable[[Settings], None])`. Sidebar `QListWidget` objectName `sidebar` and `QStackedWidget` objectName `pages`, in the order Home, Devices, Settings, Logs. `show_page(name: str)`. Size 860×560, minimum 720×480. Window icon from `resource_path("icon.png")`. Until Tasks 5–7 land, Devices/Settings/Logs are placeholder `QWidget`s with those page names.

- [ ] **Step 1: Write failing tests** (`qtbot`, a controller as in Task 3):
  - `test_home_shows_pin_grouped`: `pinLabel.text()` == `f"{pin[:3]} {pin[3:]}"`; updates after `regenerate_pin()`.
  - `test_home_qr_hidden_until_running`: `qrLabel.isVisible()` False when stopped, True when running (window shown via `qtbot.addWidget` + `show()`).
  - `test_start_stop_button_drives_controller`: click → running; text becomes `Stop server`; click → stopped.
  - `test_copy_button_sets_clipboard`
  - `test_footer_counts_connected_phones`: pair one client → contains `1 phone connected`.
  - `test_window_has_four_pages_in_order`: sidebar item texts `["Home","Devices","Settings","Logs"]`; `minimumSize() == QSize(720, 480)`.
  - `test_apply_theme_returns_scheme`: in `{"dark","light"}`; `app.style().name().lower() == "fusion"`.
- [ ] **Step 2: Run** `python -m pytest tests/test_gui_home.py -q`. Expected: FAIL.
- [ ] **Step 3: Implement.** Layout per the spec sketch: the card holds the QR on the left, address/PIN rows on the right, and the footer below.
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS. Also save a screenshot (`window.grab().save(...)` to the scratchpad) in both dark and light modes and look at it: no clipping at 720×480 or 860×560.
- [ ] **Step 5: Commit** `feat(gui): theme, main window shell and Home page`

---

### Task 5: Devices page

**Files:**
- Create: `windows_server/gui/pages/devices.py`
- Modify: `windows_server/gui/main_window.py` (replace the placeholder)
- Test: `windows_server/tests/test_gui_devices.py`

**Interfaces:**
- Consumes: `controller.devices()`, `disconnect_device`, `forget_device`, `forget_all`, `devices_changed`.
- Produces: `DevicesPage(controller)`.
  - It rebuilds its rows on `devices_changed`.
  - Each row is a widget with objectName `deviceRow-<id>`, containing `nameLabel`, `stateLabel` (`Connected`, or `Last seen <relative>` using `just now` / `N min ago` / `N h ago` / `N d ago` from `last_seen`), `disconnectButton` (connected rows only) and `forgetButton`.
  - Header: `forgetAllButton` (disabled when there are no devices).
  - `emptyLabel` with the exact Global Constraints copy, shown only when there are no devices.
  - Forget and Forget all confirm via `QMessageBox.question`.
  - Helper `relative_time(iso: str, now: datetime) -> str` is module-level so it can be tested.

- [ ] **Step 1: Write failing tests:**
  - `test_relative_time_buckets`: 30 s → `just now`; 5 min → `5 min ago`; 3 h → `3 h ago`; 2 d → `2 d ago`; a garbage string → `unknown`.
  - `test_empty_state_copy`
  - `test_paired_device_row_appears_connected`
  - `test_forget_requires_confirmation`: monkeypatched `question` returns `No` → the device stays; `Yes` → the row disappears.
  - `test_disconnect_button_only_when_connected`
- [ ] **Step 2: Run** `python -m pytest tests/test_gui_devices.py -q`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(gui): Devices page`

---

### Task 6: Settings page

**Files:**
- Create: `windows_server/gui/pages/settings.py`
- Modify: `windows_server/gui/main_window.py`
- Test: `windows_server/tests/test_gui_settings.py`

**Interfaces:**
- Consumes: `controller.settings`, `apply_settings`, `set_sensitivity`, `stop`/`start`; `utils.windows_registry.is_startup_enabled`, `enable_startup`, `disable_startup` (injected for tests).
- Produces: `SettingsPage(controller, saver: Callable[[Settings], None], startup=(is_enabled, enable, disable))`.
  - Controls: `portSpin` (QSpinBox 1024–65535), `sensitivitySlider` (QSlider 2–30, value/10, live via `set_sensitivity`, label `sensitivityValue` like `1.5×`), `autoStartCheck`, `launchWithWindowsCheck`, `closeToTrayCheck`, `saveButton`, `statusLabel` (inline result text: `Saved` or the error).
  - Save:
    - Builds `Settings`, calls `saver`, then `controller.apply_settings`.
    - Toggles the registry if the checkbox differs from `is_enabled()`. On failure it reverts the checkbox and `statusLabel` says `Couldn't change Windows startup`.
    - If a restart is needed, `QMessageBox.question("Restart server now?")` → Yes runs `stop()` then `start()`.

- [ ] **Step 1: Write failing tests:**
  - `test_fields_load_from_settings`
  - `test_save_calls_saver_with_values`
  - `test_sensitivity_applies_live`
  - `test_startup_toggle_failure_reverts_checkbox`
  - `test_port_change_while_running_offers_restart`: Yes → the controller ends `running` on the new port.
- [ ] **Step 2: Run** `python -m pytest tests/test_gui_settings.py -q`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(gui): Settings page`

---

### Task 7: Logs page + logging bridge

**Files:**
- Create: `windows_server/gui/log_bridge.py`, `windows_server/gui/pages/logs.py`
- Modify: `windows_server/utils/logger.py` (route through root), `windows_server/gui/main_window.py`
- Test: `windows_server/tests/test_gui_logs.py`

**Interfaces:**
- Produces:
  - `QtLogHandler(logging.Handler)` with `.emitter: LogEmitter(QObject)` that has `record = Signal(int, str)` (levelno, formatted text). The format is `[%(asctime)s]  %(levelname)-8s  %(name)s › %(message)s`, datefmt `%H:%M:%S`. `install_log_bridge() -> QtLogHandler` attaches it to the root logger at DEBUG.
  - `LogsPage(handler)`:
    - `logView` (read-only QPlainTextEdit, `maximumBlockCount` 2000, monospace, colour by level).
    - `levelCombo` (Debug/Info/Warning/Error, default Info), `clearButton`, `copyButton`.
    - It keeps a `deque(maxlen=2000)` of `(levelno, text)` and re-renders on filter change.
    - Auto-scroll only when the scrollbar was already at the bottom.
  - `utils/logger.get_logger`: named loggers always `propagate = True` with no own handler. In non-frozen mode a single stdout `StreamHandler` is attached once to the root logger. This fixes the source-run case where the GUI log never saw records because named loggers had `propagate = False`.

- [ ] **Step 1: Write failing tests:**
  - `test_records_from_worker_thread_reach_view`: a `threading.Thread` logs `"hello from thread"` via `get_logger("X")`; `qtbot.waitUntil` until the view contains it.
  - `test_level_filter_hides_debug`
  - `test_view_capped_at_2000_lines`: log 2100 lines → `blockCount() <= 2000`; the last line is present.
  - `test_clear_empties_view`
  - `test_get_logger_no_duplicate_stdout_lines(capsys)`: one `info` → exactly one line on stdout.
- [ ] **Step 2: Run** `python -m pytest tests/test_gui_logs.py -q`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(gui): Logs page and thread-safe logging bridge`

---

### Task 8: Tray, close-to-tray, single instance, entry point; remove Tk; packaging; docs

**Files:**
- Create: `windows_server/gui/tray.py`, `windows_server/gui/single_instance.py`, `windows_server/gui/application.py`
- Modify: `windows_server/main_gui.py`, `windows_server/gui/main_window.py` (`closeEvent`), `windows_server/build.spec`, `CLAUDE.md` (server threading/structure section, commands), `README.md` (server window description)
- Delete: `windows_server/gui/app.py`, `windows_server/gui/log_handler.py`
- Test: `windows_server/tests/test_gui_app.py`

**Interfaces:**
- Produces:
  - `TrayIcon(QSystemTrayIcon)(controller, window)`:
    - Menu actions objectNames `openAction`, `toggleServerAction` (text follows the state), `quitAction`.
    - Double-click → `window.show_and_raise()`.
    - Tooltip `Remote Touchpad — <State>`.
    - `device_paired(name)` → `showMessage("Phone paired", f"{name} can now control this PC")`.
    - `error(msg)` while the window is hidden → `showMessage("Server error", msg)`.
  - `MainWindow.closeEvent`: if `controller.settings.close_to_tray` and `QSystemTrayIcon.isSystemTrayAvailable()` → hide and ignore. Otherwise accept and emit `quit_requested`. `show_and_raise()`.
  - `single_instance.acquire(name: str) -> QLocalServer | None` (None means another instance already owns it), `notify_existing(name) -> bool` (sends `b"show"`). The owning server emits `show_requested` on that message. Name: `RemoteTouchpad-<USERNAME>`.
  - `gui/application.py`:
    - `run(argv: list[str]) -> int` builds the QApplication (`setQuitOnLastWindowClosed(False)`), applies the theme, takes the single-instance lock, installs the log bridge, and loads settings.
    - It builds the controller, window and tray.
    - `--minimized` → doesn't show the window.
    - `auto_start` → `QTimer.singleShot(0, controller.start)`.
    - Quit path: `controller.stop()` then `app.quit()`.
    - `sys.excepthook` logs uncaught GUI exceptions via `get_logger("GUI")`.
    - A failure during `controller.start()` while the window is visible → `QMessageBox.critical`.
  - `main_gui.py`: keeps the devnull stdout/stderr guard, then `sys.exit(run(sys.argv))`.
  - `build.spec`:
    - Drop the tkinter hiddenimports. Add `PySide6.QtCore`, `PySide6.QtGui`, `PySide6.QtWidgets`, `PySide6.QtNetwork`, `qrcode`.
    - `excludes` the unused Qt modules: `QtWebEngineCore`, `QtWebEngineWidgets`, `QtQml`, `QtQuick`, `Qt3DCore`, `QtMultimedia`, `QtPdf`, `QtCharts`, `QtDataVisualization`, `QtBluetooth`, `QtPositioning`, `QtSql`, `QtTest`, `tkinter`.

- [ ] **Step 1: Write failing tests:**
  - `test_close_hides_to_tray_when_enabled`: with tray available patched True, `close()` → not visible, app not quitting, controller state unchanged.
  - `test_close_quits_when_tray_unavailable`: patch `isSystemTrayAvailable` False → `quit_requested` emitted.
  - `test_quit_stops_controller`: trigger `quitAction` → FakeExecutor saw `release_all`.
  - `test_toggle_action_text_follows_state`
  - `test_device_paired_shows_tray_message`: patch `showMessage` to record.
  - `test_second_instance_notifies_first`: `acquire("RT-test-<uuid>")` returns a server; a second `acquire` returns None; `notify_existing` → the first emits `show_requested` (waitSignal).
- [ ] **Step 2: Run** `python -m pytest tests/test_gui_app.py -q`. Expected: FAIL.
- [ ] **Step 3: Implement** the tray, single instance, application, close behaviour and entry point. Delete the Tk files and grep that nothing imports them (`grep -rn "gui.app\|log_handler\|tkinter" windows_server --include=*.py` → no hits outside comments).
- [ ] **Step 4: Run** `python -m pytest tests/ -q`. Expected: PASS.
- [ ] **Step 5: Smoke-run from source:** `python main_gui.py` for ~5 s, then close it via the API in a scripted run (construct `run` pieces, start the server, take screenshots of all four pages in light and dark, quit). Look at every screenshot.
- [ ] **Step 6: Build:** `python build.py --exe`. Expected: `dist/RemoteTouchpad.exe` is produced; record its size. Launch it with `--minimized` for ~5 s and check it stays running and writes no traceback to the log. Do **not** commit `dist/`.
- [ ] **Step 7: Docs.** CLAUDE.md:
  - Tk main thread → Qt GUI thread + `ServerController`.
  - Signals replace PIN polling and `after()` flushing.
  - The `gui/` layout.
  - `pytest-qt` + offscreen.

  README: the new window, tray and QR. Stage only this task's hunks from CLAUDE.md/README.md, which carry uncommitted user edits (same technique as Phase 1 Task 7: apply edits to the `HEAD` blob and `git update-index`).
- [ ] **Step 8: Commit** `feat(gui): tray, single instance and Qt entry point; remove Tk GUI`
