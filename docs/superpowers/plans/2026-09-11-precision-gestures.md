# Precision Trackpad Gestures Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Remote Touchpad behave like a laptop trackpad — pinch-to-zoom, two-axis inertial scrolling, three-finger drag and app switching, four-finger desktop switching — over the existing WiFi/JSON transport.

**Architecture:** Gesture recognition moves out of the 729-line `touchpad_screen.dart` widget into a pure-Dart `GestureRecognizer` driven by an explicit mode-lock state machine, so pinch and two-finger scroll can coexist. The server's `ActionExecutor` gains 2-D scroll/fling accumulation, a Ctrl-held zoom channel with a stuck-modifier watchdog, and raw `mouse_event` wheel calls replacing `pyautogui.scroll`.

**Tech Stack:** Flutter 3.41.2 / Dart (client), Python 3 + pyautogui 0.9.54 + keyboard 0.13.5 + ctypes (server), pytest 9.0.3, flutter_test.

**Spec:** `docs/superpowers/specs/2026-09-11-precision-gestures-design.md`

## Global Constraints

- **Protocol changes update all three sites**, per `CLAUDE.md`: `windows_server/server/ws_server.py` (module docstring), `windows_server/server/command_parser.py` (module docstring + handlers), `flutter_app/lib/services/websocket_service.dart` (class docstring).
- **Wheel units are 1/120 notch.** `mouse_event`'s `dwData` is passed raw and unmultiplied; `120` is one notch. Never re-introduce `pyautogui.scroll`/`hscroll` — they call `_position()` and `_size()` on every invocation, adding two Win32 round-trips per tick inside the 120 Hz loop.
- **Scroll direction is content-follows-finger.** Swipe down scrolls the view up (positive `dy`). This matches existing behaviour and must not change.
- **`ActionExecutor` methods never raise.** Every OS call stays wrapped in `try/except` that logs and swallows, matching the existing file.
- **`CommandParser` never raises.** Unknown types and bad arguments log and return.
- **Recognizer time is injected, never read.** The recognizer takes `Duration` timestamps from `PointerEvent.timeStamp` and a `tick(now)` call. No `DateTime.now()`, no `Timer` inside the recognizer — that is what makes it deterministically testable.
- **Both apps ship together.** `scroll`'s `value` field is replaced outright, not aliased.

---

### Task 1: Server test scaffolding and raw wheel helpers

Replaces `pyautogui.scroll` with a direct `mouse_event` call and makes `ActionExecutor` constructible without its background thread so every later task can test it.

**Files:**
- Modify: `windows_server/server/action_executor.py:40-121`
- Modify: `windows_server/requirements.txt`
- Create: `windows_server/tests/__init__.py`
- Test: `windows_server/tests/test_action_executor.py`

**Interfaces:**
- Consumes: nothing.
- Produces: `_raw_scroll(delta: int) -> None`, `_raw_hscroll(delta: int) -> None` at module level. `ActionExecutor(start_loop: bool = True)`. `ActionExecutor._tick() -> None` draining one frame of accumulated motion.

- [ ] **Step 1: Add pytest to requirements**

In `windows_server/requirements.txt`, append:

```
pytest>=9.0.0
```

- [ ] **Step 2: Create the empty test package**

Create `windows_server/tests/__init__.py` as an empty file.

- [ ] **Step 3: Write the failing test**

Create `windows_server/tests/test_action_executor.py`:

```python
"""Unit tests for ActionExecutor.

Every test constructs the executor with start_loop=False so the 120 Hz
background thread never runs, then drives one frame at a time with _tick().
OS calls are monkeypatched at module level and recorded into lists.
"""
import pytest

from server import action_executor as ae
from server.action_executor import ActionExecutor


@pytest.fixture
def ex(monkeypatch):
    """An executor with no background thread and every OS call recorded."""
    calls = {"move": [], "scroll": [], "hscroll": []}
    monkeypatch.setattr(ae, "_raw_move", lambda dx, dy: calls["move"].append((dx, dy)))
    monkeypatch.setattr(ae, "_raw_scroll", lambda d: calls["scroll"].append(d))
    monkeypatch.setattr(ae, "_raw_hscroll", lambda d: calls["hscroll"].append(d))
    executor = ActionExecutor(start_loop=False)
    executor.calls = calls
    return executor


def test_tick_emits_no_calls_when_idle(ex):
    ex._tick()
    assert ex.calls["move"] == []
    assert ex.calls["scroll"] == []


def test_move_accumulates_and_keeps_subpixel_remainder(ex):
    ex.move(1.5, 0.0)
    ex._tick()
    assert ex.calls["move"] == [(1, 0)]

    # The 0.5 remainder survives and completes on the next half-pixel.
    ex.move(0.5, 0.0)
    ex._tick()
    assert ex.calls["move"] == [(1, 0), (1, 0)]
```

- [ ] **Step 4: Run the test to verify it fails**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: FAIL — `TypeError: __init__() got an unexpected keyword argument 'start_loop'`.

- [ ] **Step 5: Add the raw wheel helpers**

In `windows_server/server/action_executor.py`, replace the Win32 block at lines 40-47:

```python
# ── Win32 mouse_event wrappers for lowest-latency input ───────────────────────
_MOUSEEVENTF_MOVE = 0x0001
_MOUSEEVENTF_WHEEL = 0x0800
_MOUSEEVENTF_HWHEEL = 0x1000

# One wheel notch. mouse_event's dwData is passed raw and unmultiplied, so
# sub-notch deltas are legal and give high-resolution ("precision") scrolling
# in apps that honour them.
WHEEL_DELTA = 120


def _raw_move(dx: int, dy: int) -> None:
    """Apply a relative mouse move using Win32 mouse_event (no pyautogui overhead)."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_MOVE, dx, dy, 0, 0)


def _raw_scroll(delta: int) -> None:
    """Vertical wheel. `delta` is in 1/120-notch units; +120 scrolls the view up."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_WHEEL, 0, 0, delta, 0)


def _raw_hscroll(delta: int) -> None:
    """Horizontal wheel. `delta` is in 1/120-notch units; +120 scrolls the view right."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_HWHEEL, 0, 0, delta, 0)
```

- [ ] **Step 6: Make the loop optional and extract `_tick`**

In `ActionExecutor.__init__`, change the signature and the thread block. Replace lines 51-73:

```python
    def __init__(self, start_loop: bool = True) -> None:
        self._log = get_logger(self.__class__.__name__)
        self._dragging: bool = False
        # Adjustable sensitivity multiplier – can be updated live from the GUI
        self.sensitivity: float = 1.0

        # ── 120 FPS smooth movement loop ───────────────────────────────────
        # Incoming MOVE commands accumulate here; the loop drains them.
        self._pending_dx: float = 0.0
        self._pending_dy: float = 0.0
        # Scroll accumulation and fling inertia (same loop, same lock)
        self._pending_scroll_x: float = 0.0
        self._pending_scroll_y: float = 0.0
        self._scroll_vx: float = 0.0   # per-tick fling, decays every tick
        self._scroll_vy: float = 0.0
        self._scroll_friction: float = 0.975
        self._scroll_min_velocity: float = 0.5

        # Fractional carry, drained by _tick(). Instance state so a single
        # _tick() call is meaningful on its own and can be unit-tested.
        self._accum_x: float = 0.0
        self._accum_y: float = 0.0
        self._accum_scroll_x: float = 0.0
        self._accum_scroll_y: float = 0.0

        self._move_lock = threading.Lock()
        self._loop_running = True
        self._move_thread = None
        if start_loop:
            self._move_thread = threading.Thread(
                target=self._movement_loop, daemon=True, name="MoveLoop"
            )
            self._move_thread.start()

        self._log.info("ActionExecutor ready (120 FPS move loop active.)")
```

Then replace the whole `_movement_loop` body (lines 75-121) with a thin driver plus `_tick`:

```python
    def _movement_loop(self) -> None:
        """Drive _tick() at ~120 FPS until shutdown()."""
        interval = 1.0 / config.MOVEMENT_HZ
        while self._loop_running:
            t0 = time.perf_counter()
            self._tick()
            sleep_t = interval - (time.perf_counter() - t0)
            if sleep_t > 0:
                time.sleep(sleep_t)

    def _tick(self) -> None:
        """Drain one frame of accumulated move/scroll with sub-unit precision."""
        with self._move_lock:
            self._accum_x += self._pending_dx
            self._accum_y += self._pending_dy
            self._pending_dx = 0.0
            self._pending_dy = 0.0

            self._accum_scroll_x += self._pending_scroll_x
            self._accum_scroll_y += self._pending_scroll_y
            self._pending_scroll_x = 0.0
            self._pending_scroll_y = 0.0

            self._scroll_vx *= self._scroll_friction
            self._scroll_vy *= self._scroll_friction
            if abs(self._scroll_vx) < self._scroll_min_velocity:
                self._scroll_vx = 0.0
            if abs(self._scroll_vy) < self._scroll_min_velocity:
                self._scroll_vy = 0.0
            self._accum_scroll_x += self._scroll_vx
            self._accum_scroll_y += self._scroll_vy

        move_x = int(self._accum_x)
        move_y = int(self._accum_y)
        self._accum_x -= move_x   # keep sub-pixel remainder
        self._accum_y -= move_y
        if move_x != 0 or move_y != 0:
            try:
                _raw_move(move_x, move_y)
            except Exception as exc:
                self._log.error("_tick move failed: %s", exc)

        sy = int(self._accum_scroll_y)
        self._accum_scroll_y -= sy
        if sy != 0:
            try:
                _raw_scroll(sy)
            except Exception as exc:
                self._log.error("_tick scroll failed: %s", exc)

        sx = int(self._accum_scroll_x)
        self._accum_scroll_x -= sx
        if sx != 0:
            try:
                _raw_hscroll(sx)
            except Exception as exc:
                self._log.error("_tick hscroll failed: %s", exc)
```

Note `_movement_loop` now reads `config.MOVEMENT_HZ` instead of a hardcoded `1.0 / 120`, closing the discrepancy `CLAUDE.md` documents.

- [ ] **Step 7: Run the test to verify it passes**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: PASS — 2 tests.

- [ ] **Step 8: Commit**

```bash
git add windows_server/server/action_executor.py windows_server/requirements.txt windows_server/tests/
git commit -m "refactor: extract testable _tick from MoveLoop, add raw wheel helpers

Replaces pyautogui.scroll, which called _position() and _size() on every
invocation, with a direct mouse_event call. Documents that dwData is raw,
so wheel units are 1/120 notch.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 2: Two-axis scroll and fling

**Files:**
- Modify: `windows_server/server/action_executor.py` (`scroll`, `scroll_fling`)
- Test: `windows_server/tests/test_action_executor.py`

**Interfaces:**
- Consumes: `ActionExecutor(start_loop=False)`, `_tick()` from Task 1.
- Produces: `ActionExecutor.scroll(dx: float, dy: float) -> None`, `ActionExecutor.scroll_fling(vx: float, vy: float) -> None`.

- [ ] **Step 1: Write the failing tests**

Append to `windows_server/tests/test_action_executor.py`:

```python
def test_scroll_drains_both_axes(ex):
    ex.scroll(30.0, -45.0)
    ex._tick()
    assert ex.calls["scroll"] == [-45]
    assert ex.calls["hscroll"] == [30]


def test_scroll_keeps_subnotch_remainder(ex):
    ex.scroll(0.0, 0.6)
    ex._tick()
    assert ex.calls["scroll"] == []   # 0.6 rounds to 0, nothing emitted

    ex.scroll(0.0, 0.6)
    ex._tick()
    assert ex.calls["scroll"] == [1]  # carry completes the unit


def test_scroll_cancels_active_fling(ex):
    ex.scroll_fling(0.0, 40.0)
    ex.scroll(0.0, 5.0)
    assert ex._scroll_vy == 0.0


def test_fling_decays_to_zero(ex):
    ex.scroll_fling(0.0, 40.0)
    for _ in range(500):
        ex._tick()
    assert ex._scroll_vy == 0.0
    # It moved the view before stopping.
    assert sum(ex.calls["scroll"]) > 0


def test_fling_zero_cancels(ex):
    ex.scroll_fling(0.0, 40.0)
    ex.scroll_fling(0.0, 0.0)
    ex._tick()
    assert ex._scroll_vy == 0.0
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: FAIL — `TypeError: scroll() takes 2 positional arguments but 3 were given`.

- [ ] **Step 3: Implement two-axis scroll**

Replace `scroll` and `scroll_fling` in `windows_server/server/action_executor.py`:

```python
    def scroll(self, dx: float, dy: float) -> None:
        """Accumulate a scroll delta in 1/120-notch units.

        +dy scrolls the view up, +dx scrolls the view right.
        An active touch overrides fling inertia, so this cancels it.
        """
        with self._move_lock:
            self._pending_scroll_x += dx
            self._pending_scroll_y += dy
            self._scroll_vx = 0.0
            self._scroll_vy = 0.0

    def scroll_fling(self, vx: float, vy: float) -> None:
        """Start 2-D scroll inertia at the given per-tick velocity.

        (0.0, 0.0) cancels an active fling.
        """
        with self._move_lock:
            self._scroll_vx = vx
            self._scroll_vy = vy
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: PASS — 7 tests.

- [ ] **Step 5: Commit**

```bash
git add windows_server/server/action_executor.py windows_server/tests/test_action_executor.py
git commit -m "feat: two-axis scroll and fling in ActionExecutor

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 3: Pinch-zoom with stuck-modifier watchdog

Ctrl is held for the duration of the pinch and released by three independent paths, because a Ctrl left held down is disruptive enough to warrant redundancy.

**Files:**
- Modify: `windows_server/server/action_executor.py`
- Test: `windows_server/tests/test_action_executor.py`

**Interfaces:**
- Consumes: `_raw_scroll`, `_tick`, `WHEEL_DELTA` from Task 1.
- Produces: `ActionExecutor.zoom_start() -> None`, `ActionExecutor.zoom_update(scale: float) -> None`, `ActionExecutor.zoom_end() -> None`, `ActionExecutor.release_all() -> None`.

- [ ] **Step 1: Write the failing tests**

Append to `windows_server/tests/test_action_executor.py`:

```python
@pytest.fixture
def keys(monkeypatch):
    """Record every keyboard press/release as ('press'|'release', key)."""
    events = []

    class FakeKeyboard:
        @staticmethod
        def press(k):
            events.append(("press", k))

        @staticmethod
        def release(k):
            events.append(("release", k))

        @staticmethod
        def press_and_release(k):
            events.append(("tap", k))

    monkeypatch.setattr(ae, "keyboard", FakeKeyboard)
    return events


def test_zoom_holds_ctrl_for_the_whole_gesture(ex, keys):
    ex.zoom_start()
    ex.zoom_update(1.05)
    ex.zoom_update(1.05)
    assert keys == [("press", "ctrl")]

    ex.zoom_end()
    assert keys == [("press", "ctrl"), ("release", "ctrl")]


def test_zoom_emits_a_notch_once_the_step_threshold_is_crossed(ex, keys):
    ex.zoom_start()
    # 2 ** 0.10 is one full step; anything smaller must not emit yet.
    ex.zoom_update(1.01)
    assert ex.calls["scroll"] == []

    ex.zoom_update(2.0)          # log2 = 1.0, far past the 0.10 step
    assert ex.calls["scroll"][0] == 120


def test_zoom_out_emits_negative_notches(ex, keys):
    ex.zoom_start()
    ex.zoom_update(0.5)          # log2 = -1.0
    assert ex.calls["scroll"][0] == -120


def test_zoom_update_without_start_still_presses_ctrl(ex, keys):
    ex.zoom_update(1.5)
    assert ("press", "ctrl") in keys


def test_zoom_ignores_nonpositive_scale(ex, keys):
    ex.zoom_start()
    ex.zoom_update(0.0)
    ex.zoom_update(-1.0)
    assert ex.calls["scroll"] == []


def test_watchdog_releases_ctrl_after_idle_timeout(ex, keys, monkeypatch):
    now = [1000.0]
    monkeypatch.setattr(ae.time, "monotonic", lambda: now[0])

    ex.zoom_start()
    now[0] += ae._ZOOM_IDLE_TIMEOUT + 0.1
    ex._tick()
    assert ("release", "ctrl") in keys
    assert ex._zoom_active is False


def test_release_all_releases_ctrl_and_ends_drag(ex, keys, monkeypatch):
    ups = []
    monkeypatch.setattr(ae.pyautogui, "mouseDown", lambda: None)
    monkeypatch.setattr(ae.pyautogui, "mouseUp", lambda: ups.append(1))

    ex.zoom_start()
    ex.drag_start()
    ex.release_all()

    assert ("release", "ctrl") in keys
    assert ups == [1]
    assert ex._dragging is False
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: FAIL — `AttributeError: 'ActionExecutor' object has no attribute 'zoom_start'`.

- [ ] **Step 3: Add the zoom module constants and imports**

At the top of `windows_server/server/action_executor.py`, add `import math` to the imports. Below `WHEEL_DELTA`, add:

```python
# ── Pinch-zoom tuning ─────────────────────────────────────────────────────────
# Accumulated log2(scale) per emitted wheel notch. 0.10 ≈ 7% per step, which
# lines up with the zoom steps browsers use for Ctrl+wheel.
_ZOOM_STEP = 0.10

# If no zoom update arrives for this long, release Ctrl. Guards against a
# client that drops mid-pinch leaving Ctrl held down.
_ZOOM_IDLE_TIMEOUT = 0.4
```

- [ ] **Step 4: Add zoom state to `__init__`**

Inside `ActionExecutor.__init__`, before the thread block:

```python
        # ── Pinch-zoom (Ctrl held for the gesture's duration) ──────────────
        # Re-entrant: zoom_update() calls zoom_start() when a start packet
        # was dropped.
        self._zoom_lock = threading.RLock()
        self._zoom_active: bool = False
        self._zoom_accum: float = 0.0
        self._zoom_last_update: float = 0.0
```

- [ ] **Step 5: Implement the zoom methods**

Add to `ActionExecutor`, after `scroll_fling`:

```python
    # ── Pinch-zoom ───────────────────────────────────────────────────────────

    def zoom_start(self) -> None:
        """Press and hold Ctrl so subsequent wheel notches read as zoom."""
        with self._zoom_lock:
            self._zoom_last_update = time.monotonic()
            if self._zoom_active:
                return
            try:
                keyboard.press("ctrl")
                self._zoom_active = True
                self._zoom_accum = 0.0
            except Exception as exc:
                self._log.error("zoom_start() failed: %s", exc)

    def zoom_update(self, scale: float) -> None:
        """Apply one per-tick scale ratio (d_now / d_prev).

        Ratios are incremental rather than cumulative so a dropped packet
        cannot cause drift.
        """
        if scale <= 0.0:
            return
        with self._zoom_lock:
            if not self._zoom_active:
                self.zoom_start()
            self._zoom_last_update = time.monotonic()
            self._zoom_accum += math.log2(scale)
            try:
                while self._zoom_accum >= _ZOOM_STEP:
                    _raw_scroll(WHEEL_DELTA)
                    self._zoom_accum -= _ZOOM_STEP
                while self._zoom_accum <= -_ZOOM_STEP:
                    _raw_scroll(-WHEEL_DELTA)
                    self._zoom_accum += _ZOOM_STEP
            except Exception as exc:
                self._log.error("zoom_update(%r) failed: %s", scale, exc)

    def zoom_end(self) -> None:
        """Release Ctrl. Safe to call when no zoom is active."""
        with self._zoom_lock:
            if not self._zoom_active:
                return
            try:
                keyboard.release("ctrl")
            except Exception as exc:
                self._log.error("zoom_end() failed: %s", exc)
            finally:
                self._zoom_active = False
                self._zoom_accum = 0.0
```

- [ ] **Step 6: Wire the watchdog into `_tick`**

At the very top of `ActionExecutor._tick`, before the `with self._move_lock:` block:

```python
        # Watchdog: a client that vanished mid-pinch must not leave Ctrl held.
        if self._zoom_active and (
            time.monotonic() - self._zoom_last_update
        ) > _ZOOM_IDLE_TIMEOUT:
            self._log.warning("Zoom idle past %.1fs — releasing Ctrl", _ZOOM_IDLE_TIMEOUT)
            self.zoom_end()
```

- [ ] **Step 7: Implement `release_all`**

Add to `ActionExecutor`, just above `shutdown`:

```python
    def release_all(self) -> None:
        """Release every held input. Called when a client disconnects.

        Without this, a client that drops mid-drag leaves the left mouse
        button held down permanently, and one that drops mid-pinch leaves
        Ctrl held.
        """
        self.zoom_end()
        if self._dragging:
            self.drag_end()
        with self._move_lock:
            self._pending_dx = self._pending_dy = 0.0
            self._pending_scroll_x = self._pending_scroll_y = 0.0
            self._scroll_vx = self._scroll_vy = 0.0
        self._log.info("All held inputs released.")
```

- [ ] **Step 8: Run tests to verify they pass**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: PASS — 14 tests.

- [ ] **Step 9: Commit**

```bash
git add windows_server/server/action_executor.py windows_server/tests/test_action_executor.py
git commit -m "feat: pinch-zoom via held Ctrl, with idle watchdog and release_all

release_all() also fixes an existing bug: a client disconnecting mid-drag
left the left mouse button held down forever.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 4: New system actions

**Files:**
- Modify: `windows_server/server/action_executor.py` (after `win_d`)
- Test: `windows_server/tests/test_action_executor.py`

**Interfaces:**
- Produces: `app_next()`, `app_prev()`, `task_view()`, `desktop_next()`, `desktop_prev()` on `ActionExecutor`, each taking no arguments and returning `None`.

- [ ] **Step 1: Write the failing test**

Append to `windows_server/tests/test_action_executor.py`:

```python
@pytest.mark.parametrize(
    "method,expected",
    [
        ("app_next", ("alt", "tab")),
        ("app_prev", ("alt", "shift", "tab")),
        ("task_view", ("win", "tab")),
        ("desktop_next", ("ctrl", "win", "right")),
        ("desktop_prev", ("ctrl", "win", "left")),
    ],
)
def test_system_actions_send_the_right_hotkey(ex, monkeypatch, method, expected):
    sent = []
    monkeypatch.setattr(ae.pyautogui, "hotkey", lambda *keys: sent.append(keys))
    getattr(ex, method)()
    assert sent == [expected]
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -k system_actions -v`
Expected: FAIL — `AttributeError: 'ActionExecutor' object has no attribute 'app_next'`.

- [ ] **Step 3: Implement the actions**

In `windows_server/server/action_executor.py`, after `win_d`:

```python
    def app_next(self) -> None:
        """Switch to the next app (three-finger swipe right)."""
        try:
            pyautogui.hotkey("alt", "tab")
        except Exception as exc:
            self._log.error("app_next() failed: %s", exc)

    def app_prev(self) -> None:
        """Switch to the previous app (three-finger swipe left)."""
        try:
            pyautogui.hotkey("alt", "shift", "tab")
        except Exception as exc:
            self._log.error("app_prev() failed: %s", exc)

    def task_view(self) -> None:
        """Open Task View (three-finger swipe up)."""
        try:
            pyautogui.hotkey("win", "tab")
        except Exception as exc:
            self._log.error("task_view() failed: %s", exc)

    def desktop_next(self) -> None:
        """Switch to the next virtual desktop (four-finger swipe right)."""
        try:
            pyautogui.hotkey("ctrl", "win", "right")
        except Exception as exc:
            self._log.error("desktop_next() failed: %s", exc)

    def desktop_prev(self) -> None:
        """Switch to the previous virtual desktop (four-finger swipe left)."""
        try:
            pyautogui.hotkey("ctrl", "win", "left")
        except Exception as exc:
            self._log.error("desktop_prev() failed: %s", exc)
```

Also update the module docstring's "Supported actions" list to name these five.

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd windows_server && python -m pytest tests/test_action_executor.py -v`
Expected: PASS — 19 tests.

- [ ] **Step 5: Commit**

```bash
git add windows_server/server/action_executor.py windows_server/tests/test_action_executor.py
git commit -m "feat: app switching, task view and virtual desktop actions

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 5: Protocol — parser, disconnect hook, and all three docstrings

**Files:**
- Modify: `windows_server/server/command_parser.py`
- Modify: `windows_server/server/ws_server.py:126-150` (docstring and `finally` block)
- Modify: `flutter_app/lib/services/websocket_service.dart:5-24` (class docstring)
- Test: `windows_server/tests/test_command_parser.py`

**Interfaces:**
- Consumes: every `ActionExecutor` method from Tasks 2-4.
- Produces: `CommandParser.on_client_disconnected() -> None`. Packet types `zoom`, and action names `app_prev`, `app_next`, `task_view`, `desktop_prev`, `desktop_next`.

- [ ] **Step 1: Write the failing tests**

Create `windows_server/tests/test_command_parser.py`:

```python
"""Unit tests for CommandParser.

The parser is pure dispatch, so tests drive it against a recording double
rather than a real ActionExecutor.
"""
import pytest

from server.command_parser import CommandParser


class FakeExecutor:
    """Records every call as (name, args)."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name, args))
        return record


@pytest.fixture
def parser():
    p = CommandParser(FakeExecutor())
    return p


def test_scroll_passes_both_axes(parser):
    parser.parse_and_execute({"type": "scroll", "dx": 3.5, "dy": -7.0})
    assert parser._executor.calls == [("scroll", (3.5, -7.0))]


def test_scroll_fling_passes_both_axes(parser):
    parser.parse_and_execute({"type": "scroll_fling", "vx": 1.0, "vy": 2.0})
    assert parser._executor.calls == [("scroll_fling", (1.0, 2.0))]


def test_zoom_phases_dispatch_to_distinct_methods(parser):
    parser.parse_and_execute({"type": "zoom", "phase": "start", "scale": 1.0})
    parser.parse_and_execute({"type": "zoom", "phase": "update", "scale": 1.1})
    parser.parse_and_execute({"type": "zoom", "phase": "end", "scale": 1.0})
    assert parser._executor.calls == [
        ("zoom_start", ()),
        ("zoom_update", (1.1,)),
        ("zoom_end", ()),
    ]


@pytest.mark.parametrize(
    "name", ["app_prev", "app_next", "task_view", "desktop_prev", "desktop_next"]
)
def test_new_actions_dispatch(parser, name):
    parser.parse_and_execute({"type": "action", "name": name})
    assert parser._executor.calls == [(name, ())]


def test_on_client_disconnected_releases_everything(parser):
    parser.on_client_disconnected()
    assert parser._executor.calls == [("release_all", ())]


def test_malformed_packets_never_raise(parser):
    parser.parse_and_execute({"type": "scroll"})                  # missing dx/dy
    parser.parse_and_execute({"type": "zoom", "phase": "wat"})    # bad phase
    parser.parse_and_execute({"type": "nope"})                    # unknown type
    parser.parse_and_execute({})                                  # no type
    assert parser._executor.calls == []
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd windows_server && python -m pytest tests/test_command_parser.py -v`
Expected: FAIL — `scroll` is called with one positional argument, and `zoom` is an unknown packet type.

- [ ] **Step 3: Update the parser handlers**

In `windows_server/server/command_parser.py`, register the new type in `self._handlers`:

```python
            "zoom":         self._handle_zoom,
```

Add the five new names to `self._actions`:

```python
            "app_prev":     ex.app_prev,
            "app_next":     ex.app_next,
            "task_view":    ex.task_view,
            "desktop_prev": ex.desktop_prev,
            "desktop_next": ex.desktop_next,
```

Replace `_handle_scroll` and `_handle_scroll_fling`, and add `_handle_zoom`:

```python
    def _handle_scroll(self, p: dict) -> None:
        """{"type":"scroll","dx":<float>,"dy":<float>}

        +dy scrolls the view up, +dx scrolls it right. Units are 1/120 notch.
        """
        self._executor.scroll(float(p["dx"]), float(p["dy"]))

    def _handle_scroll_fling(self, p: dict) -> None:
        """{"type":"scroll_fling","vx":<float>,"vy":<float>}  (0,0) cancels"""
        self._executor.scroll_fling(float(p["vx"]), float(p["vy"]))

    def _handle_zoom(self, p: dict) -> None:
        """{"type":"zoom","phase":"start"|"update"|"end","scale":<float>}

        `scale` is a per-tick ratio (d_now / d_prev), not cumulative.
        """
        phase = str(p.get("phase", "")).lower()
        if phase == "start":
            self._executor.zoom_start()
        elif phase == "update":
            self._executor.zoom_update(float(p["scale"]))
        elif phase == "end":
            self._executor.zoom_end()
        else:
            self._log.warning("Unknown zoom phase: %r", phase)
```

Add the disconnect hook as a public method, next to `parse_and_execute`:

```python
    def on_client_disconnected(self) -> None:
        """Release held inputs when a client goes away.

        Called from the WebSocket handler's finally block. Without it, a
        client dropping mid-drag or mid-pinch leaves the mouse button or
        Ctrl held down indefinitely.
        """
        try:
            self._executor.release_all()
        except Exception as exc:
            self._log.error("release_all() failed: %s", exc)
```

Update the module docstring's packet list to match the new protocol.

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd windows_server && python -m pytest tests/ -v`
Expected: PASS — 19 executor tests plus 10 parser tests.

- [ ] **Step 5: Call the hook from the WebSocket handler**

In `windows_server/server/ws_server.py`, in `_handle_connection`, replace the `finally` block:

```python
        finally:
            # A client can vanish mid-drag or mid-pinch; release anything held.
            self._parser.on_client_disconnected()
            self._log.info("Client disconnected: %s:%s", *addr)
```

- [ ] **Step 6: Update both remaining protocol docstrings**

In `windows_server/server/ws_server.py`, replace the "JSON frame format" block in the module docstring:

```
  {"type":"move",         "dx":<float>,  "dy":<float>}
  {"type":"click",        "button":"left"|"right"|"double"}
  {"type":"scroll",       "dx":<float>,  "dy":<float>}
  {"type":"scroll_fling", "vx":<float>,  "vy":<float>}
  {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<float>}
  {"type":"key",          "text":<str>}
  {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
                                  "volume_up"|"volume_down"|"mute"|
                                  "app_prev"|"app_next"|"task_view"|
                                  "desktop_prev"|"desktop_next"}
  {"type":"drag",         "state":"start"|"end"}
```

Apply the same list to the `WebSocketService` doc comment in
`flutter_app/lib/services/websocket_service.dart`, keeping its `///` prefixes and Dart types
(`<double>`, `<String>`).

- [ ] **Step 7: Verify the server still starts**

Run: `cd windows_server && python -c "from server.command_parser import CommandParser; from server.action_executor import ActionExecutor; p = CommandParser(ActionExecutor(start_loop=False)); print('handlers', len(p._handlers), 'actions', len(p._actions))"`
Expected: `handlers 8 actions 12`

- [ ] **Step 8: Commit**

```bash
git add windows_server/server/ flutter_app/lib/services/websocket_service.dart windows_server/tests/
git commit -m "feat: zoom and 2-axis scroll packets, release held inputs on disconnect

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 6: Dart gesture event types

Pure data. No logic, no tests of its own — Task 7 exercises it.

**Files:**
- Create: `flutter_app/lib/services/gesture_events.dart`

**Interfaces:**
- Produces: `Contact`, `GestureEvent` and its subclasses, `ZoomPhase`, `DragPhase`, `SwipeDirection`, all consumed by Tasks 7-10.

- [ ] **Step 1: Create the file**

Create `flutter_app/lib/services/gesture_events.dart`:

```dart
import 'dart:ui' show Offset;

/// One finger on the touch surface at one instant.
///
/// The recognizer consumes contacts rather than Flutter pointer events so it
/// stays free of UI dependencies — and so the same normalised stream could
/// feed an HID report encoder if the Bluetooth path is ever revisited.
class Contact {
  const Contact({
    required this.id,
    required this.position,
    required this.timestamp,
  });

  final int id;
  final Offset position;

  /// Monotonic time from `PointerEvent.timeStamp`. Never `DateTime.now()` —
  /// injected time is what makes the recognizer deterministically testable.
  final Duration timestamp;
}

/// Base type for everything the recognizer emits.
sealed class GestureEvent {
  const GestureEvent();
}

/// Relative cursor movement, in already-scaled pixels.
class MoveGesture extends GestureEvent {
  const MoveGesture(this.dx, this.dy);
  final double dx;
  final double dy;
}

/// Scroll delta in 1/120-notch units. +dy scrolls the view up, +dx right.
class ScrollGesture extends GestureEvent {
  const ScrollGesture(this.dx, this.dy);
  final double dx;
  final double dy;
}

/// Scroll inertia handed to the server, which decays it. (0, 0) cancels.
class FlingGesture extends GestureEvent {
  const FlingGesture(this.vx, this.vy);
  final double vx;
  final double vy;
}

enum ZoomPhase { start, update, end }

/// Pinch. [scale] is a per-tick ratio (distance now / distance last tick),
/// so a dropped packet cannot cause drift. It is 1.0 for start and end.
class ZoomGesture extends GestureEvent {
  const ZoomGesture(this.phase, this.scale);
  final ZoomPhase phase;
  final double scale;
}

/// [button] is 'left', 'right' or 'double'.
class ClickGesture extends GestureEvent {
  const ClickGesture(this.button);
  final String button;
}

enum DragPhase { start, end }

class DragGesture extends GestureEvent {
  const DragGesture(this.phase);
  final DragPhase phase;
}

enum SwipeDirection { left, right, up, down }

/// A multi-finger swipe. Fires once per touch session.
class SwipeGesture extends GestureEvent {
  const SwipeGesture(this.fingers, this.direction);
  final int fingers;
  final SwipeDirection direction;
}
```

- [ ] **Step 2: Verify it analyses cleanly**

Run: `cd flutter_app && flutter analyze lib/services/gesture_events.dart`
Expected: `No issues found!`

- [ ] **Step 3: Commit**

```bash
git add flutter_app/lib/services/gesture_events.dart
git commit -m "feat: typed gesture event model for the recognizer

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 7: Recognizer core — pointer, tap, long-press, double-tap-drag

Ports the existing single-finger behaviour verbatim, including every timing constant, before any new gesture is added.

**Files:**
- Create: `flutter_app/lib/services/gesture_recognizer.dart`
- Test: `flutter_app/test/gesture_recognizer_test.dart`

**Interfaces:**
- Consumes: `Contact`, `MoveGesture`, `ClickGesture`, `DragGesture`, `DragPhase` from Task 6.
- Produces: `TouchpadGestureRecognizer({double sensitivity})` with `Stream<GestureEvent> get events`, and methods `pointerDown(Contact)`, `pointerMove(Contact)`, `pointerUp(int id, Duration now)`, `cancel()`, `tick(Duration now)`, `dispose()`. Constants `kTapMaxMs`, `kTapMoveThreshold`, `kLongPressMs`, `kDoubleTapDragMs`.

- [ ] **Step 1: Write the failing tests**

Create `flutter_app/test/gesture_recognizer_test.dart`:

```dart
import 'dart:ui' show Offset;

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_touchpad/services/gesture_events.dart';
import 'package:remote_touchpad/services/gesture_recognizer.dart';

/// Collects everything the recognizer emits so tests can assert on it.
class Harness {
  Harness({double sensitivity = 1.0})
      : recognizer = TouchpadGestureRecognizer(sensitivity: sensitivity) {
    recognizer.events.listen(events.add);
  }

  final TouchpadGestureRecognizer recognizer;
  final List<GestureEvent> events = [];

  Duration _now = Duration.zero;

  void down(int id, double x, double y) => recognizer.pointerDown(
        Contact(id: id, position: Offset(x, y), timestamp: _now),
      );

  void move(int id, double x, double y) => recognizer.pointerMove(
        Contact(id: id, position: Offset(x, y), timestamp: _now),
      );

  void up(int id) => recognizer.pointerUp(id, _now);

  /// Advance time and let the recognizer act on it.
  Future<void> advance(int ms) async {
    _now += Duration(milliseconds: ms);
    recognizer.tick(_now);
    await Future<void>.delayed(Duration.zero); // let the stream drain
  }

  List<T> of<T>() => events.whereType<T>().toList();
}

void main() {
  test('quick tap emits a left click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>().single.button, 'left');
  });

  test('slow tap does not click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kTapMaxMs + 50);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>(), isEmpty);
  });

  test('tap that drifts past the move threshold does not click', () async {
    final h = Harness();
    h.down(1, 100, 100);
    h.move(1, 100 + kTapMoveThreshold + 5, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(0);

    expect(h.of<ClickGesture>(), isEmpty);
  });

  test('one finger moving emits accumulated movement on tick', () async {
    final h = Harness(sensitivity: 2.0);
    h.down(1, 100, 100);
    h.move(1, 105, 110);
    await h.advance(16);

    final m = h.of<MoveGesture>().single;
    expect(m.dx, 10.0); // 5px * 2.0 sensitivity
    expect(m.dy, 20.0);
  });

  test('holding one finger past the long-press window starts a drag', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);

    h.up(1);
    await h.advance(0);
    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });

  test('tap then press within the window starts a drag immediately', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(80);
    h.up(1);
    await h.advance(50); // well inside kDoubleTapDragMs
    h.down(1, 100, 100);
    await h.advance(0);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);
  });

  test('cancel ends an active drag', () async {
    final h = Harness();
    h.down(1, 100, 100);
    await h.advance(kLongPressMs + 20);
    h.recognizer.cancel();
    await h.advance(0);

    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: FAIL — `Error: Couldn't resolve the package 'remote_touchpad/services/gesture_recognizer.dart'`.

- [ ] **Step 3: Implement the recognizer core**

Create `flutter_app/lib/services/gesture_recognizer.dart`:

```dart
import 'dart:async';
import 'dart:ui' show Offset;

import 'gesture_events.dart';

// ── Timing and distance constants ────────────────────────────────────────────
// Ported verbatim from the pre-refactor touchpad_screen.dart.

/// A press shorter than this, with little drift, is a tap.
const int kTapMaxMs = 250;

/// Drift past this many pixels turns a tap into a move.
const double kTapMoveThreshold = 12.0;

/// One finger held still this long begins a drag.
const int kLongPressMs = 500;

/// Pressing again within this long after a tap lifts begins a drag at once.
const int kDoubleTapDragMs = 300;

/// What the current touch session has been resolved to.
enum _Mode { idle, point, drag }

/// Recognises trackpad gestures from a stream of [Contact]s.
///
/// Pure Dart: no widgets, no timers, no wall-clock reads. Time arrives via
/// [Contact.timestamp] and [tick], which is what makes behaviour testable.
class TouchpadGestureRecognizer {
  TouchpadGestureRecognizer({this.sensitivity = 1.5});

  /// Multiplies raw finger deltas before they become cursor movement.
  double sensitivity;

  final _controller = StreamController<GestureEvent>.broadcast();
  Stream<GestureEvent> get events => _controller.stream;

  final Map<int, Offset> _positions = {};
  int get _fingers => _positions.length;

  _Mode _mode = _Mode.idle;

  // Pending cursor movement, flushed by tick().
  double _pendingDx = 0.0;
  double _pendingDy = 0.0;

  // Single-finger tap / long-press state.
  Duration? _downAt;
  Offset? _downPos;
  Duration? _lastTapLiftAt;

  void _emit(GestureEvent e) => _controller.add(e);

  // ── Input ──────────────────────────────────────────────────────────────────

  void pointerDown(Contact c) {
    _positions[c.id] = c.position;

    if (_fingers == 1) {
      _downAt = c.timestamp;
      _downPos = c.position;

      final lift = _lastTapLiftAt;
      if (lift != null &&
          (c.timestamp - lift).inMilliseconds < kDoubleTapDragMs) {
        // Tap-then-hold: begin the drag immediately, no long-press wait.
        _lastTapLiftAt = null;
        _mode = _Mode.drag;
        _emit(const DragGesture(DragPhase.start));
      } else {
        _lastTapLiftAt = null;
        _mode = _Mode.point;
      }
    }
  }

  void pointerMove(Contact c) {
    final prev = _positions[c.id];
    if (prev == null) return;
    _positions[c.id] = c.position;

    if (_fingers != 1) return;

    final down = _downPos;
    if (down != null && (c.position - down).distance > kTapMoveThreshold) {
      // Drifted too far to still be a tap or a pending long-press.
      _downPos = null;
    }

    final dx = (c.position.dx - prev.dx) * sensitivity;
    final dy = (c.position.dy - prev.dy) * sensitivity;
    if (dx.abs() > 0.1 || dy.abs() > 0.1) {
      _pendingDx += dx;
      _pendingDy += dy;
    }
  }

  void pointerUp(int id, Duration now) {
    final wasOne = _fingers == 1;
    _positions.remove(id);
    if (_fingers != 0 || !wasOne) return;

    if (_mode == _Mode.drag) {
      _emit(const DragGesture(DragPhase.end));
      _lastTapLiftAt = null; // a drag ending is not a tap
      _reset();
      return;
    }

    final downAt = _downAt;
    if (downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds < kTapMaxMs) {
      _lastTapLiftAt = now;
      _emit(const ClickGesture('left'));
    }
    _reset();
  }

  /// A pointer was cancelled by the system — abandon the session cleanly.
  void cancel() {
    if (_mode == _Mode.drag) _emit(const DragGesture(DragPhase.end));
    _positions.clear();
    _reset();
  }

  // ── Clock ──────────────────────────────────────────────────────────────────

  /// Called at the UI's flush rate. Emits accumulated movement and fires
  /// time-based transitions such as long-press.
  void tick(Duration now) {
    final downAt = _downAt;
    if (_mode == _Mode.point &&
        _fingers == 1 &&
        downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds >= kLongPressMs) {
      _mode = _Mode.drag;
      _emit(const DragGesture(DragPhase.start));
    }

    if (_pendingDx.abs() > 0.05 || _pendingDy.abs() > 0.05) {
      _emit(MoveGesture(
        double.parse(_pendingDx.toStringAsFixed(2)),
        double.parse(_pendingDy.toStringAsFixed(2)),
      ));
      _pendingDx = 0.0;
      _pendingDy = 0.0;
    }
  }

  void _reset() {
    _mode = _Mode.idle;
    _downAt = null;
    _downPos = null;
    _pendingDx = 0.0;
    _pendingDy = 0.0;
  }

  void dispose() => _controller.close();
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: PASS — 7 tests.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/services/gesture_recognizer.dart flutter_app/test/gesture_recognizer_test.dart
git commit -m "feat: extract TouchpadGestureRecognizer with single-finger behaviour

Time is injected rather than read, so tap, long-press and double-tap-drag
timings are deterministic under test.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 8: Two-finger mode lock — scroll, pinch, right-click

The heart of the change. Two fingers can mean scroll, zoom, or a right-click tap, so the session locks to one on the first threshold crossed and holds it until every finger lifts.

**Files:**
- Modify: `flutter_app/lib/services/gesture_recognizer.dart`
- Test: `flutter_app/test/gesture_recognizer_test.dart`

**Interfaces:**
- Consumes: everything from Task 7.
- Produces: constants `kScrollThreshold`, `kZoomThreshold`, `kScrollScale`, `kFlingBoost`, `kTwoFingerTapMaxMs`. `_Mode` gains `twoUndecided`, `scroll`, `zoom`.

- [ ] **Step 1: Write the failing tests**

Append to the `main()` body in `flutter_app/test/gesture_recognizer_test.dart`:

```dart
  test('two fingers translating together lock into scroll', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    // Move both down by well past the scroll threshold.
    h.move(1, 100, 200 + kScrollThreshold + 10);
    h.move(2, 140, 200 + kScrollThreshold + 10);
    await h.advance(16);

    final s = h.of<ScrollGesture>();
    expect(s, isNotEmpty);
    expect(s.last.dy, greaterThan(0)); // swipe down scrolls the view up
    expect(h.of<ZoomGesture>(), isEmpty);
  });

  /// Two fingers at x=100 and x=300, spread symmetrically about their midpoint.
  ///
  /// Steps must be small: `pointerMove` delivers one finger at a time, so a
  /// large first step drifts the centroid past `kScrollThreshold` and the
  /// session locks into SCROLL before the spread is ever evaluated. At 6px per
  /// finger the intermediate centroid drift is 3px, well under the threshold.
  Future<void> pinch(Harness h, double step, int steps) async {
    var left = 100.0;
    var right = 300.0;
    for (var i = 0; i < steps; i++) {
      left -= step;
      right += step;
      h.move(1, left, 200);
      h.move(2, right, 200);
      await h.advance(16);
    }
  }

  test('two fingers spreading apart lock into zoom', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5);

    final z = h.of<ZoomGesture>();
    expect(z.first.phase, ZoomPhase.start);
    expect(z.last.scale, greaterThan(1.0)); // spreading zooms in
    expect(h.of<ScrollGesture>(), isEmpty);
  });

  test('pinching in emits a scale below 1', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, -6, 5);

    expect(h.of<ZoomGesture>().last.scale, lessThan(1.0));
  });

  test('a locked scroll never becomes a zoom', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);   // lock into scroll
    h.move(2, 140, 260);
    await h.advance(16);
    h.move(1, 40, 260);    // now spread far apart
    h.move(2, 240, 260);
    await h.advance(16);

    expect(h.of<ZoomGesture>(), isEmpty);
  });

  test('lifting from a scroll emits a fling', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    h.move(1, 100, 260);
    h.move(2, 140, 260);
    await h.advance(16);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<FlingGesture>().single.vy, greaterThan(0));
  });

  test('lifting from a zoom emits the end phase', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 300, 200);
    await pinch(h, 6, 5);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<ZoomGesture>().last.phase, ZoomPhase.end);
  });

  test('a quick two-finger tap emits a right click', () async {
    final h = Harness();
    h.down(1, 100, 200);
    h.down(2, 140, 200);
    await h.advance(100);
    h.up(1);
    h.up(2);
    await h.advance(0);

    expect(h.of<ClickGesture>().single.button, 'right');
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: FAIL — `Undefined name 'kScrollThreshold'`.

- [ ] **Step 3: Add the two-finger constants and modes**

In `flutter_app/lib/services/gesture_recognizer.dart`, add below `kDoubleTapDragMs`:

```dart
/// Centroid travel that locks a two-finger session into scrolling.
const double kScrollThreshold = 10.0;

/// Change in mean contact spread that locks a two-finger session into zoom.
const double kZoomThreshold = 16.0;

/// Finger pixels → 1/120-notch scroll units.
const double kScrollScale = 1.5;

/// Multiplier turning the last scroll delta into fling velocity.
const double kFlingBoost = 5.0;

/// A two-finger press shorter than this, without movement, is a right click.
const int kTwoFingerTapMaxMs = 350;
```

Extend the mode enum:

```dart
enum _Mode { idle, point, drag, twoUndecided, scroll, zoom }
```

- [ ] **Step 4: Add two-finger state fields**

Inside `TouchpadGestureRecognizer`, after the single-finger state block:

```dart
  // ── Two-finger session state ───────────────────────────────────────────────
  Duration? _twoDownAt;
  Offset _twoStartCentroid = Offset.zero;
  double _twoStartSpread = 0.0;
  Offset _lastCentroid = Offset.zero;
  double _lastSpread = 0.0;
  double _lastScrollDx = 0.0;
  double _lastScrollDy = 0.0;

  Offset get _centroid {
    if (_positions.isEmpty) return Offset.zero;
    var sum = Offset.zero;
    for (final p in _positions.values) {
      sum += p;
    }
    return sum / _positions.length.toDouble();
  }

  /// Mean distance from the centroid — the pinch measure.
  double get _spread {
    if (_positions.length < 2) return 0.0;
    final c = _centroid;
    var total = 0.0;
    for (final p in _positions.values) {
      total += (p - c).distance;
    }
    return total / _positions.length;
  }
```

- [ ] **Step 5: Enter the two-finger mode on the second pointer down**

In `pointerDown`, replace the `if (_fingers == 1) { ... }` block's closing brace with an `else if` branch:

```dart
    } else if (_fingers == 2) {
      _mode = _Mode.twoUndecided;
      _twoDownAt = c.timestamp;
      _twoStartCentroid = _centroid;
      _twoStartSpread = _spread;
      _lastCentroid = _twoStartCentroid;
      _lastSpread = _twoStartSpread;
      _lastScrollDx = 0.0;
      _lastScrollDy = 0.0;
      // Any pending single-finger movement or tap is void now.
      _pendingDx = 0.0;
      _pendingDy = 0.0;
      _downPos = null;
    }
```

- [ ] **Step 6: Handle two-finger movement**

In `pointerMove`, replace `if (_fingers != 1) return;` with a dispatch, keeping the existing single-finger body under the `_fingers == 1` branch:

```dart
    if (_fingers == 2) {
      _handleTwoFingerMove();
      return;
    }
    if (_fingers != 1) return;
```

Then add the handler:

```dart
  void _handleTwoFingerMove() {
    final centroid = _centroid;
    final spread = _spread;

    if (_mode == _Mode.twoUndecided) {
      final travel = (centroid - _twoStartCentroid).distance;
      final spreadChange = (spread - _twoStartSpread).abs();

      final scrollScore = travel / kScrollThreshold;
      final zoomScore = spreadChange / kZoomThreshold;

      if (scrollScore < 1.0 && zoomScore < 1.0) return; // still undecided

      // First threshold crossed wins; a tie goes to the larger overshoot.
      if (zoomScore > scrollScore) {
        _mode = _Mode.zoom;
        _lastSpread = spread;
        _emit(const ZoomGesture(ZoomPhase.start, 1.0));
      } else {
        _mode = _Mode.scroll;
        _lastCentroid = centroid;
      }
      return;
    }

    if (_mode == _Mode.scroll) {
      final dy = (centroid.dy - _lastCentroid.dy) * kScrollScale;
      // Content follows the finger: swiping right moves content right, which
      // is a leftward view scroll, so dx is negated.
      final dx = -(centroid.dx - _lastCentroid.dx) * kScrollScale;
      _lastCentroid = centroid;
      if (dx.abs() > 0.1 || dy.abs() > 0.1) {
        _lastScrollDx = dx;
        _lastScrollDy = dy;
        _emit(ScrollGesture(dx, dy));
      }
    } else if (_mode == _Mode.zoom) {
      if (_lastSpread <= 0.0 || spread <= 0.0) return;
      final ratio = spread / _lastSpread;
      _lastSpread = spread;
      if ((ratio - 1.0).abs() > 0.001) {
        _emit(ZoomGesture(ZoomPhase.update, ratio));
      }
    }
  }
```

- [ ] **Step 7: Close out the two-finger session on lift**

A session must not restart when fingers lift one at a time — after a two-finger scroll, the finger
still on the glass must not start moving the cursor. `_Mode.spent` means "this session is over,
ignore everything until the glass is clear."

Add `spent` to the enum:

```dart
enum _Mode { idle, point, drag, twoUndecided, scroll, zoom, spent }
```

Add the early return at the very top of `pointerMove`, before the `_positions[c.id]` lookup:

```dart
    if (_mode == _Mode.spent) return;
```

Replace `pointerUp` **in its entirety** with:

```dart
  void pointerUp(int id, Duration now) {
    _positions.remove(id);
    final m = _mode;

    if (m == _Mode.twoUndecided || m == _Mode.scroll || m == _Mode.zoom) {
      _finishTwoFingerSession(now);
    } else if (m == _Mode.drag) {
      if (_positions.isEmpty) {
        _emit(const DragGesture(DragPhase.end));
        _lastTapLiftAt = null; // a drag ending is not a tap
        _reset();
      }
    } else if (m == _Mode.point) {
      if (_positions.isEmpty) _finishTap(now);
    } else if (m == _Mode.spent) {
      if (_positions.isEmpty) _reset();
    }
  }

  void _finishTap(Duration now) {
    final downAt = _downAt;
    if (downAt != null &&
        _downPos != null &&
        (now - downAt).inMilliseconds < kTapMaxMs) {
      _lastTapLiftAt = now;
      _emit(const ClickGesture('left'));
    }
    _reset();
  }

  void _finishTwoFingerSession(Duration now) {
    if (_mode == _Mode.scroll) {
      // Amplify the last delta into a fling; the server decays it.
      _emit(FlingGesture(
        _lastScrollDx * kFlingBoost,
        _lastScrollDy * kFlingBoost,
      ));
    } else if (_mode == _Mode.zoom) {
      _emit(const ZoomGesture(ZoomPhase.end, 1.0));
    } else if (_mode == _Mode.twoUndecided) {
      final downAt = _twoDownAt;
      if (downAt != null &&
          (now - downAt).inMilliseconds < kTwoFingerTapMaxMs) {
        _emit(const ClickGesture('right'));
      }
    }
    _twoDownAt = null;
    _lastScrollDx = 0.0;
    _lastScrollDy = 0.0;
    _downAt = null;
    _downPos = null;
    _mode = _positions.isEmpty ? _Mode.idle : _Mode.spent;
  }
```

Also extend `cancel()` to finish a live two-finger session:

```dart
  void cancel() {
    if (_mode == _Mode.drag) _emit(const DragGesture(DragPhase.end));
    if (_mode == _Mode.zoom) _emit(const ZoomGesture(ZoomPhase.end, 1.0));
    _positions.clear();
    _reset();
  }
```

`tick`'s long-press branch already requires `_mode == _Mode.point`, so it cannot fire during a
two-finger session. Confirm that guard is present rather than adding a new one.

- [ ] **Step 8: Run tests to verify they pass**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: PASS — 14 tests.

- [ ] **Step 9: Commit**

```bash
git add flutter_app/lib/services/gesture_recognizer.dart flutter_app/test/gesture_recognizer_test.dart
git commit -m "feat: two-finger mode lock for scroll, pinch-zoom and right click

Scroll and zoom are disambiguated by centroid travel vs spread change, then
locked until every finger lifts.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 9: Three- and four-finger gestures

Three fingers mean either a swipe or a drag. They are told apart by time: crossing the distance threshold quickly is a swipe; still being down after the hold window is a drag.

**Files:**
- Modify: `flutter_app/lib/services/gesture_recognizer.dart`
- Test: `flutter_app/test/gesture_recognizer_test.dart`

**Interfaces:**
- Produces: constants `kSwipeThreshold`, `kThreeHoldMs`. `_Mode` gains `multiUndecided`, `swipe`, `drag3`.

- [ ] **Step 1: Write the failing tests**

Append to `main()` in `flutter_app/test/gesture_recognizer_test.dart`:

```dart
  /// Puts [n] fingers down in a row at y=200.
  void putDown(Harness h, int n) {
    for (var i = 0; i < n; i++) {
      h.down(i + 1, 100.0 + i * 40, 200);
    }
  }

  /// Moves [n] fingers by the same offset.
  void shift(Harness h, int n, double dx, double dy) {
    for (var i = 0; i < n; i++) {
      h.move(i + 1, 100.0 + i * 40 + dx, 200 + dy);
    }
  }

  test('three fingers swiping up opens task view', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, 0, -(kSwipeThreshold + 10));
    await h.advance(16);

    final s = h.of<SwipeGesture>().single;
    expect(s.fingers, 3);
    expect(s.direction, SwipeDirection.up);
  });

  test('three-finger swipe fires only once per session', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, 0, -(kSwipeThreshold + 10));
    await h.advance(16);
    shift(h, 3, 0, -(kSwipeThreshold * 4));
    await h.advance(16);

    expect(h.of<SwipeGesture>().length, 1);
  });

  test('three fingers swiping right switches to the next app', () async {
    final h = Harness();
    putDown(h, 3);
    shift(h, 3, kSwipeThreshold + 10, 0);
    await h.advance(16);

    expect(h.of<SwipeGesture>().single.direction, SwipeDirection.right);
  });

  test('three fingers held still then moved becomes a drag', () async {
    final h = Harness();
    putDown(h, 3);
    await h.advance(kThreeHoldMs + 20);

    expect(h.of<DragGesture>().single.phase, DragPhase.start);

    shift(h, 3, 20, 0);
    await h.advance(16);
    expect(h.of<MoveGesture>(), isNotEmpty);

    h.up(1);
    await h.advance(0);
    expect(h.of<DragGesture>().last.phase, DragPhase.end);
  });

  test('four fingers swiping right switches virtual desktop', () async {
    final h = Harness();
    putDown(h, 4);
    shift(h, 4, kSwipeThreshold + 10, 0);
    await h.advance(16);

    final s = h.of<SwipeGesture>().single;
    expect(s.fingers, 4);
    expect(s.direction, SwipeDirection.right);
  });

  test('four fingers swiping up is a distinct vertical gesture', () async {
    final h = Harness();
    putDown(h, 4);
    shift(h, 4, 0, -(kSwipeThreshold + 10));
    await h.advance(16);

    expect(h.of<SwipeGesture>().single.direction, SwipeDirection.up);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd flutter_app && flutter test test/gesture_recognizer_test.dart`
Expected: FAIL — `Undefined name 'kSwipeThreshold'`.

- [ ] **Step 3: Add constants and modes**

In `gesture_recognizer.dart`, below `kTwoFingerTapMaxMs`:

```dart
/// Centroid travel that triggers a multi-finger swipe.
const double kSwipeThreshold = 22.0;

/// Three fingers still down this long without swiping become a drag.
const int kThreeHoldMs = 300;
```

```dart
enum _Mode {
  idle, point, drag, twoUndecided, scroll, zoom, spent,
  multiUndecided, swipe, drag3,
}
```

- [ ] **Step 4: Add multi-finger state**

Inside the class:

```dart
  // ── Three/four-finger session state ────────────────────────────────────────
  int _multiFingers = 0;
  Duration? _multiDownAt;
  Offset _multiStartCentroid = Offset.zero;
```

- [ ] **Step 5: Enter the multi-finger mode**

In `pointerDown`, add a third branch after the two-finger one:

```dart
    } else if (_fingers >= 3) {
      _mode = _Mode.multiUndecided;
      _multiFingers = _fingers;
      _multiDownAt = c.timestamp;
      _multiStartCentroid = _centroid;
      _lastCentroid = _multiStartCentroid;
      _pendingDx = 0.0;
      _pendingDy = 0.0;
      _downPos = null;
    }
```

- [ ] **Step 6: Handle multi-finger movement**

In `pointerMove`, add before the `_fingers == 2` dispatch:

```dart
    if (_fingers >= 3) {
      _handleMultiFingerMove();
      return;
    }
```

```dart
  void _handleMultiFingerMove() {
    final centroid = _centroid;

    if (_mode == _Mode.multiUndecided) {
      final delta = centroid - _multiStartCentroid;
      if (delta.distance <= kSwipeThreshold) return;

      _mode = _Mode.swipe;
      final horizontal = delta.dx.abs() > delta.dy.abs();
      final direction = horizontal
          ? (delta.dx > 0 ? SwipeDirection.right : SwipeDirection.left)
          : (delta.dy > 0 ? SwipeDirection.down : SwipeDirection.up);
      _emit(SwipeGesture(_multiFingers, direction));
      return;
    }

    if (_mode == _Mode.drag3) {
      final dx = (centroid.dx - _lastCentroid.dx) * sensitivity;
      final dy = (centroid.dy - _lastCentroid.dy) * sensitivity;
      _lastCentroid = centroid;
      if (dx.abs() > 0.1 || dy.abs() > 0.1) {
        _pendingDx += dx;
        _pendingDy += dy;
      }
    }
    // _Mode.swipe: already fired for this session; ignore further movement.
  }
```

- [ ] **Step 7: Promote a held three-finger session to a drag in `tick`**

In `tick`, after the existing long-press block:

```dart
    final multiDownAt = _multiDownAt;
    if (_mode == _Mode.multiUndecided &&
        _multiFingers == 3 &&
        multiDownAt != null &&
        (now - multiDownAt).inMilliseconds >= kThreeHoldMs) {
      _mode = _Mode.drag3;
      _lastCentroid = _centroid;
      _emit(const DragGesture(DragPhase.start));
    }
```

- [ ] **Step 8: Close out the multi-finger session on lift**

In `pointerUp`, add one branch to the `if/else` chain, immediately after the two-finger branch and
before the `_Mode.drag` branch:

```dart
    } else if (m == _Mode.multiUndecided ||
        m == _Mode.swipe ||
        m == _Mode.drag3) {
      _finishMultiFingerSession();
```

Add the finisher next to `_finishTwoFingerSession`. Like the two-finger case it ends in `spent`
unless the glass is clear, so a swipe releasing one finger at a time cannot restart as a new
gesture:

```dart
  void _finishMultiFingerSession() {
    if (_mode == _Mode.drag3) _emit(const DragGesture(DragPhase.end));
    _multiFingers = 0;
    _multiDownAt = null;
    _pendingDx = 0.0;
    _pendingDy = 0.0;
    _downAt = null;
    _downPos = null;
    _mode = _positions.isEmpty ? _Mode.idle : _Mode.spent;
  }
```

Extend `cancel()` to end a `drag3` too, alongside the existing drag and zoom lines:

```dart
    if (_mode == _Mode.drag3) _emit(const DragGesture(DragPhase.end));
```

- [ ] **Step 9: Run the full Dart suite**

Run: `cd flutter_app && flutter test`
Expected: PASS — 20 recognizer tests plus the existing smoke test.

- [ ] **Step 10: Commit**

```bash
git add flutter_app/lib/services/gesture_recognizer.dart flutter_app/test/gesture_recognizer_test.dart
git commit -m "feat: three- and four-finger swipes plus three-finger drag

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 10: Wire TouchpadScreen to the recognizer

Deletes the widget's gesture state entirely and replaces it with a serializer.

**Files:**
- Modify: `flutter_app/lib/screens/touchpad_screen.dart:27-337`
- Test: `flutter_app/test/widget_test.dart` (verify it still passes)

**Interfaces:**
- Consumes: `TouchpadGestureRecognizer` and every event type from Tasks 6-9.
- Produces: nothing new; this is the integration point.

- [ ] **Step 1: Replace the state fields**

In `_TouchpadScreenState`, delete every gesture-state field — `_pointers`, `_prevPositions`, `_tapDownTime`, `_tapDownPos`, `_dragging`, `_longPressTimer`, `_twoFingerStartY`, `_scrollMode`, `_lastScrollDelta`, `_multiFingerStartY`, `_multiFingerSwiped`, `_pendingDx`, `_pendingDy`, `_lastTapLiftTime`, `_doubleTapDragging`, `_twoFingerDownTime`, `_twoFingerMoved`, `_twoFingerWasActive`, and the `_tapMoveThreshold` / `_tapMaxMs` / `_longPressMs` / `_scrollThreshold` / `_swipeThreshold` / `_doubleTapDragMs` constants — and add:

```dart
  late final TouchpadGestureRecognizer _recognizer;
  StreamSubscription<GestureEvent>? _gestureSub;
  Timer? _tickTimer;
  Duration _clock = Duration.zero;
```

Keep `_showKeyboard`, `_connected`, `_connSub`, `_sensitivity`.

Add the imports:

```dart
import '../services/gesture_events.dart';
import '../services/gesture_recognizer.dart';
```

- [ ] **Step 2: Build and drive the recognizer in `initState`**

Replace the `_moveTimer` block in `initState`:

```dart
    _recognizer = TouchpadGestureRecognizer(sensitivity: _sensitivity);
    _gestureSub = _recognizer.events.listen(_onGesture);

    // Drive the recognizer's clock at 120 Hz. This both flushes accumulated
    // movement and fires the time-based transitions (long-press, 3-finger hold).
    _tickTimer = Timer.periodic(const Duration(microseconds: 8334), (_) {
      _clock += const Duration(microseconds: 8334);
      _recognizer.tick(_clock);
    });
```

- [ ] **Step 3: Replace the pointer handlers with forwarding**

Delete `_onPointerDown`, `_onPointerMove`, `_onPointerUp`, `_onPointerCancel`, `_flushMove`,
`_move`, `_scroll` and `_scrollFling` in their entirety. **Keep `_click`** — `_onGesture` reuses it.
Add:

```dart
  Contact _contact(PointerEvent e) => Contact(
        id: e.pointer,
        position: e.localPosition,
        timestamp: e.timeStamp,
      );

  void _onPointerDown(PointerDownEvent e) {
    // A new touch cancels any inertia still running on the server.
    _sendJson({'type': 'scroll_fling', 'vx': 0.0, 'vy': 0.0});
    _recognizer.pointerDown(_contact(e));
  }

  void _onPointerMove(PointerMoveEvent e) => _recognizer.pointerMove(_contact(e));

  void _onPointerUp(PointerUpEvent e) =>
      _recognizer.pointerUp(e.pointer, e.timeStamp);

  void _onPointerCancel(PointerCancelEvent e) => _recognizer.cancel();
```

- [ ] **Step 4: Add the serializer**

```dart
  /// Translates recognizer output into protocol packets. This is the only
  /// place in the widget that knows the wire format.
  void _onGesture(GestureEvent g) {
    switch (g) {
      case MoveGesture(:final dx, :final dy):
        _sendJson({'type': 'move', 'dx': dx, 'dy': dy});
      case ScrollGesture(:final dx, :final dy):
        _sendJson({'type': 'scroll', 'dx': dx, 'dy': dy});
      case FlingGesture(:final vx, :final vy):
        _sendJson({'type': 'scroll_fling', 'vx': vx, 'vy': vy});
      case ZoomGesture(:final phase, :final scale):
        _sendJson({'type': 'zoom', 'phase': phase.name, 'scale': scale});
      case ClickGesture(:final button):
        _click(button); // existing helper — adds haptics and sends the packet
      case DragGesture(:final phase):
        if (phase == DragPhase.start) HapticFeedback.mediumImpact();
        _sendJson({'type': 'drag', 'state': phase.name});
      case SwipeGesture(:final fingers, :final direction):
        final name = _swipeAction(fingers, direction);
        if (name != null) {
          HapticFeedback.lightImpact();
          _sendJson({'type': 'action', 'name': name});
        }
    }
  }

  /// Maps a swipe to a server action name, or null if unbound.
  String? _swipeAction(int fingers, SwipeDirection d) {
    if (fingers == 3) {
      return switch (d) {
        SwipeDirection.left => 'app_prev',
        SwipeDirection.right => 'app_next',
        SwipeDirection.up => 'task_view',
        SwipeDirection.down => 'win_d',
      };
    }
    if (fingers >= 4) {
      return switch (d) {
        SwipeDirection.left => 'desktop_prev',
        SwipeDirection.right => 'desktop_next',
        SwipeDirection.up => 'volume_up',
        SwipeDirection.down => 'volume_down',
      };
    }
    return null;
  }
```

- [ ] **Step 5: Keep sensitivity in sync and clean up**

In the `_SensitivitySheet` callback, change `setState(() => _sensitivity = v)` to also update the recognizer:

```dart
                    onChanged: (v) => setState(() {
                      _sensitivity = v;
                      _recognizer.sensitivity = v;
                    }),
```

In `dispose`, replace the `_moveTimer` teardown:

```dart
    _tickTimer?.cancel();
    _gestureSub?.cancel();
    _recognizer.dispose();
```

Delete the `if (_dragging) _sendJson(...)` line from `dispose` — `cancel()` handles it.

- [ ] **Step 6: Verify the app analyses and tests pass**

Run: `cd flutter_app && flutter analyze && flutter test`
Expected: `No issues found!` then all tests PASS.

- [ ] **Step 7: Commit**

```bash
git add flutter_app/lib/screens/touchpad_screen.dart
git commit -m "refactor: drive TouchpadScreen from TouchpadGestureRecognizer

The widget keeps no gesture state; it forwards contacts in and serialises
typed events out.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 11: Update CLAUDE.md and verify end-to-end on hardware

**Files:**
- Modify: `CLAUDE.md` (wire protocol, client structure, config sections)

- [ ] **Step 1: Update the protocol block in CLAUDE.md**

Replace the wire-protocol code block with the new packet list from Task 5 Step 6, and add a line after it:

```markdown
Wheel units are 1/120 notch — `mouse_event`'s `dwData` is passed raw, so sub-notch deltas give
high-resolution scrolling in apps that honour them. Never reintroduce `pyautogui.scroll`: it calls
`_position()` and `_size()` on every invocation.
```

- [ ] **Step 2: Update the client-structure and config notes**

In the "Client structure" section, replace the sentence about `TouchpadScreen` batching deltas with:

```markdown
`TouchpadScreen` owns no gesture state. It forwards `Contact`s to
`services/gesture_recognizer.dart` — a pure-Dart mode-lock state machine with injected time — and
serialises the typed events it emits. A 120 Hz timer drives `recognizer.tick()`, which both flushes
accumulated movement and fires time-based transitions (long-press, three-finger hold).
```

In "Config and settings", delete the `MOVEMENT_HZ` discrepancy note — `_movement_loop` now reads
`config.MOVEMENT_HZ` (Task 1).

In "Known stale code", leave the `test_server.py` entry but add:

```markdown
Real tests live in `windows_server/tests/` (`python -m pytest tests/ -v`) and
`flutter_app/test/gesture_recognizer_test.dart`.
```

- [ ] **Step 3: Run both suites**

Run: `cd windows_server && python -m pytest tests/ -v`
Expected: PASS — 29 tests.

Run: `cd flutter_app && flutter analyze && flutter test`
Expected: `No issues found!` and all tests PASS.

- [ ] **Step 4: Manual verification on hardware**

Start the server (`cd windows_server && python main_gui.py`) and the app
(`cd flutter_app && flutter run`), connect, then confirm each:

- Pinch in and out zooms in Chrome and in VS Code.
- Two-finger vertical scroll works, and horizontal scroll works on a wide page or in Excel.
  **If horizontal scrolls the wrong way, flip the sign on `dx` in `_handleTwoFingerMove`** — this is
  the one direction the spec flagged as needing hardware confirmation.
- Flicking two fingers and lifting keeps scrolling, then decays.
- Three fingers held then dragged moves a window; three-finger swipes give Alt+Tab, Alt+Shift+Tab,
  Task View and show-desktop.
- Four-finger left/right switches virtual desktops; four-finger up/down changes volume.
- Single-finger tap, two-finger tap, long-press drag and double-tap-drag all still behave as before.

Then the two disconnect tests, which are the point of `release_all`:

- Start a pinch, and while holding it kill the server window. Ctrl must not be left held —
  confirm by typing in any text field.
- Start a long-press drag, and while dragging kill the server. The left mouse button must not be
  left held down.

- [ ] **Step 5: Commit**

```bash
git add CLAUDE.md
git commit -m "docs: update CLAUDE.md for the gesture protocol and recognizer

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```
