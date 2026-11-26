# Phase 3: Presentation tab + laser overlay Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Presentation tab on the phone (touchpad + Prev/Next/Start/Black/End + laser toggle)
and a click-through red laser dot on the PC that leaves a trail fading out over 1.5 s.

**Architecture:** Two new packets, `present` and `laser`. `ActionExecutor` maps `present` to
keys, choosing Start's key by the foreground app, and holds the laser flag. A callback re-emits
the flag through `ServerController` as a queued Qt signal. The GUI's `LaserOverlay` shows one
full-screen, click-through `QWidget` per screen, painting a pure-Python `LaserTrail`. On the
phone, `PresentationBody` reuses `TouchpadSurface` and owns the laser's on/off lifecycle.

**Tech Stack:** Python 3.12, PySide6 ≥ 6.8, pyautogui, ctypes Win32, pytest + pytest-qt;
Flutter/Dart, shared_preferences, flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-26-phase3-presentation-design.md`

## Global Constraints

- Branch `feat/phase3-presentation`. Never commit `CLAUDE.md`, `README.md`, `ARCHITECTURE.md`,
  `windows_server/build/`, `windows_server/dist/`, `__pycache__/`, `server.log` or `settings.json`.
- `CommandParser` never raises: bad packets are logged and dropped.
- `ActionExecutor` never imports Qt. The overlay never touches `server.*` (only the controller does).
- The trail lasts exactly `TRAIL_SECONDS = 1.5`. Alpha and width fall linearly to 0 at 1.5 s.
- The overlay's `QTimer` runs only while the laser is on. A still cursor with a faded trail
  causes no repaint.
- The enum value name `presentation` is a persisted key: never rename it.
- `TouchpadSurface` is reused unchanged.
- Server tests: `cd windows_server && python -m pytest tests/ -v`. Client:
  `cd flutter_app && flutter analyze && flutter test`. The only allowed failure is the known
  `widget_test.dart` one.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A slideshow started after the laser was turned on** opens its own topmost window. The dot
   must still be on top within about 1 s (Task 6: `test_tick_reasserts_topmost_every_60_ticks`).
2. **Cursor parked for minutes with the laser on.** After the trail fades there must be zero
   repaints, not 60/s of full-screen redraws (Task 6: `test_idle_ticks_do_not_repaint`).
3. **The last bit of the tail must be erased.** The tick on which the trail becomes idle still
   repaints the previous bounds, so no red smear is left behind (Task 6:
   `test_tail_is_erased_when_trail_goes_idle`).
4. **A projector unplugged mid-talk.** The overlay for the removed screen is destroyed, and the
   next tick neither crashes nor paints to it (Task 6: `test_screen_removed_drops_overlay`).
5. **Foreground detection fails** (access denied, no window, odd title). Start must still press
   F5 and never raise (Task 1: `test_foreground_app_never_raises`; Task 2:
   `test_start_falls_back_to_f5_when_detection_raises`).

---

### Task 1: Foreground app detection

**Files:**
- Create: `windows_server/server/foreground.py`
- Test: `windows_server/tests/test_foreground.py`

**Interfaces:**
- Produces: `classify(process_name: str, title: str) -> str` returning `"powerpoint"`,
  `"slides"` or `"other"`; `foreground_app() -> str` (same values, never raises).

- [ ] **Step 1: Write the failing tests**

```python
from server.foreground import classify, foreground_app

@pytest.mark.parametrize("proc,title,expected", [
    ("POWERPNT.EXE", "Deck - PowerPoint", "powerpoint"),
    ("powerpnt.exe", "PowerPoint Slide Show - Deck", "powerpoint"),
    ("chrome.exe", "Q3 review - Google Slides - Google Chrome", "slides"),
    ("msedge.exe", "Q3 review - Google Slides - Work - Microsoft Edge", "slides"),
    ("chrome.exe", "Inbox - Gmail", "other"),
    ("notepad.exe", "Google Slides notes.txt - Notepad", "other"),   # only browsers count
    ("", "", "other"),
])
def test_classify(proc, title, expected):
    assert classify(proc, title) == expected

def test_foreground_app_never_raises():
    assert foreground_app() in ("powerpoint", "slides", "other")
```

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_foreground.py -v` → FAIL (ModuleNotFoundError).

- [ ] **Step 3: Implement `server/foreground.py`.**
  - `classify`: compare the base name case-insensitively. `powerpnt.exe` → powerpoint. One of
    `chrome.exe`, `msedge.exe`, `firefox.exe`, `brave.exe`, `opera.exe` with `"Google Slides"`
    in the title → slides. Else other.
  - `foreground_app`: ctypes `user32.GetForegroundWindow`, `GetWindowTextLengthW` /
    `GetWindowTextW`, `GetWindowThreadProcessId`, then
    `kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION=0x1000, False, pid)` and
    `QueryFullProcessImageNameW`, and `CloseHandle` in a `finally`. The whole body sits in
    `try/except Exception` → `"other"`.

- [ ] **Step 4: Run the tests.** Same command → PASS.

- [ ] **Step 5: Commit.** `git add server/foreground.py tests/test_foreground.py` →
  `feat(server): detect PowerPoint or Google Slides in the foreground`

---

### Task 2: `ActionExecutor.present` and the laser flag

**Files:**
- Modify: `windows_server/server/action_executor.py` (imports; `__init__`; new section after
  the system actions; `release_all`)
- Test: `windows_server/tests/test_action_executor.py`

**Interfaces:**
- Consumes: `server.foreground.foreground_app` (imported by name into `action_executor`, so
  tests patch `ae.foreground_app`).
- Produces: `ActionExecutor.present(action: str) -> None`;
  `ActionExecutor.set_laser(on: bool) -> None`; `ActionExecutor.laser_on: bool` (read-only
  property); attribute `ActionExecutor.on_laser_change: Optional[Callable[[bool], None]] = None`;
  module constant `PRESENT_ACTIONS = frozenset({"next", "prev", "start", "end", "black"})`.

- [ ] **Step 1: Write the failing tests.** Add a `keys` fixture that monkeypatches
  `ae.pyautogui.press` and `ae.pyautogui.hotkey` to record `("press", key)` /
  `("hotkey", *keys)` into a list.

```python
@pytest.mark.parametrize("action,expected", [
    ("next", ("press", "right")), ("prev", ("press", "left")),
    ("end", ("press", "esc")), ("black", ("press", "b")),
])
def test_present_maps_keys(ex, keys, action, expected):
    ex.present(action); assert keys == [expected]

@pytest.mark.parametrize("app,expected", [
    ("powerpoint", ("press", "f5")), ("slides", ("hotkey", "ctrl", "f5")),
    ("other", ("press", "f5")),
])
def test_start_picks_key_by_foreground_app(ex, keys, monkeypatch, app, expected):
    monkeypatch.setattr(ae, "foreground_app", lambda: app)
    ex.present("start"); assert keys == [expected]

def test_start_falls_back_to_f5_when_detection_raises(ex, keys, monkeypatch):
    def boom(): raise OSError("access denied")
    monkeypatch.setattr(ae, "foreground_app", boom)
    ex.present("start"); assert keys == [("press", "f5")]

def test_present_unknown_action_presses_nothing(ex, keys):
    ex.present("rewind"); assert keys == []

def test_set_laser_calls_back_only_on_change(ex):
    seen = []; ex.on_laser_change = seen.append
    ex.set_laser(True); ex.set_laser(True); ex.set_laser(False)
    assert seen == [True, False] and ex.laser_on is False

def test_set_laser_without_callback_does_not_raise(ex):
    ex.set_laser(True); ex.set_laser(False)

def test_release_all_turns_laser_off(ex):
    seen = []; ex.on_laser_change = seen.append
    ex.set_laser(True); ex.release_all()
    assert seen == [True, False]
```

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_action_executor.py -v` → new tests FAIL (AttributeError).

- [ ] **Step 3: Implement.**
  - Key map: next→`right`, prev→`left`, end→`esc`, black→`b`. Start: `hotkey("ctrl","f5")`
    for slides, else `press("f5")`. Detection is wrapped in `try/except` → treated as other.
  - Unknown action → warning log, no key. pyautogui errors are logged, not raised, like the
    other actions.
  - Laser state lives under a new `threading.Lock` (`_laser_lock`). The callback is invoked
    **outside** the lock, and only when the value changed. A callback that raises is logged.
    With no callback, log one warning per executor ("laser overlay not available (headless)")
    the first time it turns on.
  - `release_all()` ends with `self.set_laser(False)`.

- [ ] **Step 4: Run the tests.** Same command → all PASS.

- [ ] **Step 5: Commit.** `feat(server): present keys and laser flag in ActionExecutor`

---

### Task 3: `present` and `laser` packets in `CommandParser`

**Files:**
- Modify: `windows_server/server/command_parser.py` (docstring protocol block, `_handlers`, two
  handlers)
- Modify: `windows_server/server/ws_server.py` (module docstring protocol block only)
- Test: `windows_server/tests/test_command_parser.py`

**Interfaces:**
- Consumes: `ActionExecutor.present`, `ActionExecutor.set_laser`, `PRESENT_ACTIONS` (Task 2).

- [ ] **Step 1: Write the failing tests** (using the file's existing recording double):
  - `test_present_dispatches_each_action`: for each of the five actions,
    `{"type":"present","action":a}` → `present(a)`. `"NEXT"` is lower-cased to `"next"`.
  - `test_present_unknown_action_dropped`: `"rewind"` and a missing `action` → no call, no raise.
  - `test_laser_on_off_dispatch`: `{"on":True}` → `set_laser(True)`; `{"on":False}` →
    `set_laser(False)`.
  - `test_laser_non_bool_dropped`: `"true"`, `1`, `None` and a missing `on` → no call, no raise.

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_command_parser.py -v` → FAIL.

- [ ] **Step 3: Implement** `_handle_present` (validates against `PRESENT_ACTIONS`, otherwise
  warns) and `_handle_laser` (`isinstance(on, bool)`, otherwise warns). Add both packet lines to
  the protocol blocks in `command_parser.py` and `ws_server.py`, in the spec's format:
  `{"type":"present","action":"next"|"prev"|"start"|"end"|"black"}` and
  `{"type":"laser","on":<bool>}`.

- [ ] **Step 4: Run the tests.** Same command → PASS.

- [ ] **Step 5: Commit.** `feat(server): present and laser packets`

---

### Task 4: `ServerController.laser_changed`

**Files:**
- Modify: `windows_server/gui/controller.py` (signals, `start()`, `_teardown()`, new `_on_laser`)
- Test: `windows_server/tests/test_controller.py`

**Interfaces:**
- Consumes: `executor.on_laser_change` attribute (Task 2). `FakeExecutor` accepts it as a plain
  attribute.
- Produces: `ServerController.laser_changed = Signal(bool)`, always emitted on the GUI thread.

- [ ] **Step 1: Write the failing tests** (`ctrl`/`made` fixtures, `start_running` from conftest):
  - `test_laser_callback_reaches_gui_thread`: start, then call `made[0].on_laser_change(True)`
    from a `threading.Thread`; `qtbot.waitSignal(ctrl.laser_changed)` args == `[True]`.
  - `test_stale_laser_on_dropped_but_off_forwarded`: start, keep `cb = made[0].on_laser_change`,
    `ctrl.stop()`, record emissions into a list, `cb(True)`, `cb(False)`, `qtbot.wait(100)`;
    the list after stop is `[False]` (no True).
  - `test_stop_emits_laser_off`: start, then `with qtbot.waitSignal(ctrl.laser_changed)` →
    `ctrl.stop()`; args == `[False]`.

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_controller.py -v` → FAIL.

- [ ] **Step 3: Implement.**
  - Private `_laser = Signal(int, bool)` connected to `_on_laser(gen, on)`. In `start()`, after
    building the executor: `executor.on_laser_change = lambda on: self._laser.emit(gen, on)`.
  - `_on_laser` emits `laser_changed(on)` unless `on` is true and `gen != self._generation`.
  - `_teardown()` emits `laser_changed.emit(False)` after `release_all()`, directly, so the dot
    hides even if the executor's callback didn't fire.

- [ ] **Step 4: Run the tests.** Same command → PASS.

- [ ] **Step 5: Commit.** `feat(gui): bridge the laser flag to a Qt signal`

---

### Task 5: `LaserTrail` (pure model)

**Files:**
- Create: `windows_server/gui/laser_trail.py`
- Test: `windows_server/tests/test_laser_trail.py`

**Interfaces:**
- Produces, in `gui/laser_trail.py`:
  - Constants `TRAIL_SECONDS = 1.5`, `MIN_STEP = 1.0` (px), `DOT_RADIUS = 20.0`,
    `TRAIL_MAX_WIDTH = 10.0`.
  - `Segment = tuple[tuple[float, float], tuple[float, float], float, float]`, meaning
    `(p0, p1, alpha 0..1, width px)`.
  - `class LaserTrail` with `add(t: float, x: float, y: float) -> None`,
    `prune(t: float) -> None`, `segments(t: float) -> list[Segment]`,
    `bounds(t: float) -> tuple[float, float, float, float] | None` (x, y, w, h),
    `cursor -> tuple[float, float] | None` (property), `idle(t: float) -> bool`,
    `clear() -> None`.

Semantics (the implementer can't infer these):
- `add` always updates `cursor`. It stores a sample only if the point is at least `MIN_STEP`
  from the *previous cursor* (not the last stored sample), so a still cursor never stores
  anything.
- A segment `p0→p1` takes its age from **p0** (the older end): `alpha = 1 - age/TRAIL_SECONDS`,
  `width = TRAIL_MAX_WIDTH * alpha`. Segments with `alpha <= 0` are omitted.
- `prune(t)` drops samples with `t - ts >= TRAIL_SECONDS`.
- `bounds` covers every live sample plus `cursor`, padded by `DOT_RADIUS + 2` on each side.
  It returns None only when `cursor` is None.
- `idle(t)` is true when fewer than 2 samples are left after pruning **and** the last `add`
  didn't store a sample.

- [ ] **Step 1: Write the failing tests**, all with explicit `t` values:
  - `test_still_cursor_stores_nothing`: add `(0,100,100)` then `(0.5,100.4,100)` → `segments` empty, `cursor == (100.4,100)`.
  - `test_alpha_and_width_fall_linearly`: add at t=0 (0,0), and at t=0.75 (100,0); `segments(0.75)` → one segment, alpha `== pytest.approx(0.5)`, width `== pytest.approx(5.0)`.
  - `test_segment_gone_at_1_5_s`: same samples; `prune(1.5)`; `segments(1.5) == []`.
  - `test_bounds_covers_trail_and_glow`: samples (0,0) t=0 and (100,50) t=0.1 → `bounds(0.1) == (-22, -22, 144, 94)`.
  - `test_idle_after_fade_with_still_cursor`: move then stop; `idle(1.0)` is False; after `add(1.6, same point)` and `prune(1.6)`, `idle(1.6)` is True.
  - `test_clear_empties_everything`: after `clear()`, `segments` is empty and `cursor is None`.

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_laser_trail.py -v` → FAIL.

- [ ] **Step 3: Implement** with a `collections.deque` of `(t, x, y)`.

- [ ] **Step 4: Run the tests.** Same command → PASS.

- [ ] **Step 5: Commit.** `feat(gui): laser trail model with 1.5 s linear fade`

---

### Task 6: `LaserOverlay` windows, wired into the app shell

**Files:**
- Create: `windows_server/gui/laser_overlay.py`
- Modify: `windows_server/gui/application.py` (`AppShell.__init__`, `AppShell.quit`)
- Test: `windows_server/tests/test_laser_overlay.py`, `windows_server/tests/test_gui_app.py`

**Interfaces:**
- Consumes: `LaserTrail` and constants (Task 5); `ServerController.laser_changed` (Task 4).
- Produces:
  - `LaserOverlay(QObject)` with
    `__init__(self, clock: Callable[[], float] = time.monotonic, cursor: Callable[[], QPoint] = QCursor.pos, parent=None)`,
    `set_on(on: bool) -> None`, `is_on: bool` (property), `overlays: list[_ScreenOverlay]`
    (property), `_tick() -> None` (public to tests, like `ActionExecutor._tick`), and slots
    `_on_screen_added(screen)` / `_on_screen_removed(screen)`. Class constants
    `TICK_MS = 16` and `TOPMOST_EVERY = 60`.
  - `_ScreenOverlay(QWidget)` with `__init__(self, screen: QScreen, trail: LaserTrail, clock)`
    and `raise_topmost() -> None`.
  - `AppShell.laser: LaserOverlay`.

Tick algorithm (pinned):
```
self._ticks += 1
if self._ticks % TOPMOST_EVERY == 0: ov.raise_topmost() for each overlay   # even when idle
t = clock(); p = cursor()
trail.add(t, p.x(), p.y()); trail.prune(t)
idle = trail.idle(t)
if idle and self._was_idle: return          # nothing changed since last paint
dirty = union(self._last_bounds, trail.bounds(t))   # old rect erases the tail
for ov in overlays: if screen geometry intersects dirty: ov.update(dirty mapped via mapFromGlobal)
self._last_bounds = trail.bounds(t); self._was_idle = idle
```
The dot is drawn at the cursor even when idle. A still cursor is idle, and the dot stays painted
from the last repaint, so skipping the repaint doesn't make the dot vanish.

- [ ] **Step 1: Write the failing tests** (pytest-qt, offscreen, a fake clock and a fake
  cursor returning a mutable `QPoint`):
  - `test_set_on_shows_one_overlay_per_screen_and_starts_timer`: `len(overlays) == len(QGuiApplication.screens())`; all visible; timer active.
  - `test_set_off_hides_stops_timer_and_clears_trail`.
  - `test_overlay_flags_are_click_through`: `windowFlags()` include `WindowTransparentForInput`, `WindowStaysOnTopHint`, `Tool`, `WindowDoesNotAcceptFocus`, `FramelessWindowHint`; `WA_TransparentForMouseEvents` set.
  - `test_moving_cursor_repaints_dirty_rect_only`: replace each overlay's `update` with a recorder. After a move, one call whose rect is smaller than the screen and contains the cursor.
  - `test_idle_ticks_do_not_repaint` *(Review Focus 2)*: move, then advance the clock 2 s with a still cursor, tick until idle, clear the recorder, tick 10 more times → zero calls.
  - `test_tail_is_erased_when_trail_goes_idle` *(Review Focus 3)*: the tick on which `idle` first turns true makes one update whose rect contains the previous tick's bounds.
  - `test_tick_reasserts_topmost_every_60_ticks` *(Review Focus 1)*: patch `raise_topmost` to count; 120 ticks → 2 calls per overlay.
  - `test_screen_removed_drops_overlay` *(Review Focus 4)*: `_on_screen_removed(screen)` → overlay closed and gone from `overlays`; `_tick()` does not raise; `_on_screen_added(screen)` brings it back.
  - In `test_gui_app.py`, `test_laser_signal_drives_overlay`: `controller.laser_changed.emit(True)` → `shell.laser.is_on`; `shell.quit()` → `not shell.laser.is_on`.

- [ ] **Step 2: Run and see them fail.** `python -m pytest tests/test_laser_overlay.py tests/test_gui_app.py -v` → FAIL.

- [ ] **Step 3: Implement.**
  - Flags and attributes exactly as the spec's "Window flags per overlay". Each overlay
    `setGeometry(screen.geometry())`. It follows its screen's `geometryChanged`.
  - The manager connects `QGuiApplication.instance().screenAdded/screenRemoved` to the two slots.
  - `_ScreenOverlay.paintEvent` clips to `event.rect()`. It draws each segment as a round-capped
    red line (`QColor(255, 40, 40)`, the segment's alpha and width), then the dot at
    `mapFromGlobal(cursor)`: about 4 concentric discs from radius `DOT_RADIUS` down to 5, with
    rising alpha, and a solid core. Antialiasing on.
  - Win32 belt and braces (`SetWindowLongW(GWL_EXSTYLE, … | WS_EX_LAYERED | WS_EX_TRANSPARENT |
    WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)` after first show) and `raise_topmost()`
    (`SetWindowPos(HWND_TOPMOST, …, SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE)`) are skipped when
    `QGuiApplication.platformName() == "offscreen"`.
  - `AppShell.__init__`: `self.laser = LaserOverlay()`;
    `controller.laser_changed.connect(self.laser.set_on)`. `AppShell.quit` calls
    `self.laser.set_on(False)` before `controller.stop()`.

- [ ] **Step 4: Run the tests.** Same command → PASS, then the full server suite
  `python -m pytest tests/ -v` → all green.

- [ ] **Step 5: Commit.** `feat(gui): click-through laser overlay with fading trail`

---

### Task 7: `TabKind.presentation` and the laser preference

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`
- Test: `flutter_app/test/tab_model_test.dart`, `flutter_app/test/tab_overview_test.dart`

**Interfaces:**
- Produces: `TabKind.presentation` (label `'Presentation'`, icon `Icons.slideshow`,
  min 0.3, max 3.0, divisions 27, default 1.5), declared **after** `airMouse`;
  `bool TabsController.laserOn` (key `presentation.laser`, default true, a non-bool stored value
  reads as true); `void TabsController.setLaserOn(bool on)` (persists, `notifyListeners()`).

- [ ] **Step 1: Update and add the tests.**
  - `tab_model_test.dart`: the default test's `available` becomes
    `[TabKind.airMouse, TabKind.presentation]`. The "open appends" test's final `available`
    becomes `[TabKind.presentation]`.
  - New `laserOn defaults to true and persists`: `setLaserOn(false)` → `_restart()` reads false.
  - New `corrupt laser pref reads as true`: mock `{'presentation.laser': 'yes'}` → `laserOn` is true.
  - New `presentation tab restores after restart`: open presentation → `_restart()` → tabs
    contain it and it is active.
  - `tab_overview_test.dart` "New tab is hidden once every kind is open": open both `airMouse`
    and `presentation`.

- [ ] **Step 2: Run and see them fail.** `flutter test test/tab_model_test.dart test/tab_overview_test.dart` → FAIL.

- [ ] **Step 3: Implement.** Read the pref with `_prefs.get(key)` and an `is bool` check, so a
  corrupt value can't throw.

- [ ] **Step 4: Run the tests.** Same command → PASS. `HomeShell`'s `switch` will now fail
  `flutter analyze` as non-exhaustive. Add a temporary
  `TabKind.presentation => const SizedBox.expand()` arm, which Task 9 replaces.

- [ ] **Step 5: Commit.** `feat(app): Presentation tab kind and laser preference`

---

### Task 8: `PresentationBody`

**Files:**
- Create: `flutter_app/lib/widgets/presentation_body.dart`
- Test: `flutter_app/test/presentation_body_test.dart`

**Interfaces:**
- Consumes: `TouchpadSurface(send:, sensitivity:)`; `TabsController.laserOn` / `setLaserOn` (Task 7).
- Produces: `PresentationBody({super.key, required void Function(Map<String, dynamic>) send, required double sensitivity, required bool connected, required TabsController tabs})`.
  Widget keys: `Key('present.prev')`, `Key('present.next')`, `Key('present.start')`,
  `Key('present.black')`, `Key('present.end')`, `Key('present.laser')`.

- [ ] **Step 1: Write the failing widget tests** with a recording `send` (list of packets) and a
  mock-prefs `TabsController`. Always end each test with `await tester.pumpWidget(const SizedBox())`
  so the surface's 120 Hz timer is disposed.
  - `sends laser on at mount when the preference is on`: `sent` contains `{'type':'laser','on':true}`.
  - `sends no laser on at mount when the preference is off`.
  - `toggle flips the preference and sends the new state`: tap `present.laser` → `{'on':false}` sent and `tabs.laserOn` is false.
  - `dispose sends laser off`: pump `SizedBox` → the last laser packet is `{'on':false}`.
  - `reconnect re-sends laser on`: rebuild with `connected:false` then `connected:true` → a second `{'on':true}`.
  - `each button sends its present action`: five taps → `next`, `prev`, `start`, `black`, `end` in order.
  - `Prev/Next fire on touch down`: `tester.startGesture` on `present.next`, `pump()` → `{'type':'present','action':'next'}` already sent before `up()`.

- [ ] **Step 2: Run and see them fail.** `flutter test test/presentation_body_test.dart` → FAIL.

- [ ] **Step 3: Implement.**
  - Lifecycle as in the spec's "Laser lifecycle" list. `dispose` always sends `laser off`.
  - Buttons use `GestureDetector(onTapDown:)`: `HapticFeedback.mediumImpact()` on Prev/Next,
    `selectionClick()` on the rest.
  - Layout: in portrait, a `Column` with the surface at `flex: 55` and the controls at
    `flex: 45` (small-button row above two big Prev/Next buttons). In landscape (`OrientationBuilder`),
    a `Row` with the surface `Expanded` and the controls in a fixed-width column of about 240 px.
  - Colours come from `AppTheme`. The laser toggle shows red when on.

- [ ] **Step 4: Run the tests.** Same command → PASS.

- [ ] **Step 5: Commit.** `feat(app): Presentation tab body with laser lifecycle`

---

### Task 9: Shell wiring and client protocol docs

**Files:**
- Modify: `flutter_app/lib/screens/home_shell.dart` (`_body()`)
- Modify: `flutter_app/lib/services/websocket_service.dart` (doc-comment protocol block only)
- Test: `flutter_app/test/home_shell_test.dart`

**Interfaces:**
- Consumes: `PresentationBody` (Task 8).

- [ ] **Step 1: Write the failing test** `presentation tab builds PresentationBody`: `tabs.open(TabKind.presentation)`, pump the shell → `find.byType(PresentationBody)` finds one; background the app as the existing test does → `findsNothing`.

- [ ] **Step 2: Run and see it fail.** `flutter test test/home_shell_test.dart` → FAIL.

- [ ] **Step 3: Implement.** Replace the temporary arm with
  `PresentationBody(key: const ValueKey(TabKind.presentation), send: _send, sensitivity: sensitivity, connected: _connected, tabs: _tabs)`.
  Add the two packet lines to the `websocket_service.dart` protocol block.

- [ ] **Step 4: Run the tests.** `flutter analyze` → no issues; `flutter test` → all green
  except the known `widget_test.dart` failure.

- [ ] **Step 5: Commit.** `feat(app): host the Presentation tab in HomeShell`

---

### Task 10: CLAUDE.md and README.md (edit, do not commit)

**Files:**
- Modify: `CLAUDE.md` (protocol block; the threading-model paragraph gets one line on the laser
  callback → `laser_changed` → `LaserOverlay`; "Held input must always be released" gets a line
  that `release_all()` turns the laser off; client structure gets `PresentationBody`'s laser
  lifecycle), `README.md` (feature list + the two packets)

- [ ] **Step 1: Make the edits.**
- [ ] **Step 2: Leave them uncommitted.** These files already carry the user's own uncommitted
  edits. Report the diff to the user instead of committing it.

---

### Task 11: Hardware gate (manual, done by the user)

Run `python main_gui.py` and `flutter run`, then go through the spec's **Manual** checklist,
items 1–7 including 3a, 3b and the multi-monitor gate (item 4). Record the pass/fail of each in
the PR description. If item 4 fails, apply the spec's `GetCursorPos` fallback in
`LaserOverlay._tick` as a follow-up task with its own test before calling the phase done. If the
performance check fails, apply the spec's sample cap or 30 Hz repaint fallback.
