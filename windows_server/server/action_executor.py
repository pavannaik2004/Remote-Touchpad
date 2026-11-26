# ─────────────────────────────────────────────
# server/action_executor.py  –  OS action layer
# ─────────────────────────────────────────────
"""
ActionExecutor wraps every OS interaction in its own method.
All methods are guarded with try/except so a single bad call
never brings down the server.

Supported actions
-----------------
move(dx, dy)         – relative cursor movement
click(button)        – left / right / double click
scroll(dx, dy)       – 2-axis scroll delta (float, 1/120-notch units;
                        +dy scrolls up, +dx scrolls right; cancels fling)
scroll_fling(vx, vy) – start 2-axis scroll inertia (float per-tick velocity;
                        (0.0, 0.0) cancels; decays at config.MOVEMENT_HZ,
                        currently 120 Hz)
zoom_start()         – press and hold Ctrl for the duration of a pinch
zoom_update(scale)   – apply one per-tick pinch scale ratio as wheel notches
zoom_end()           – release Ctrl; safe to call when no zoom is active
key(text)            – type arbitrary text
enter()              – press Enter
backspace()          – press Backspace
alt_tab()            – Alt + Tab (app switcher)
win_d()              – Win + D  (show desktop)
app_next()           – Alt + Tab (switch to next app)
app_prev()           – Alt + Shift + Tab (switch to previous app)
task_view()          – Win + Tab (open task view)
desktop_next()       – Ctrl + Win + Right (switch to next virtual desktop)
desktop_prev()       – Ctrl + Win + Left (switch to previous virtual desktop)
volume_up()          – media volume up
volume_down()        – media volume down
mute()               – media mute toggle
media_play_pause()   – media play/pause key (also media_next/_prev/_stop)
hotkey(names)        – press a combo of keys.KEYS names, release in reverse
drag_start()         – hold primary mouse button
drag_end()           – release primary mouse button
key_down(name)       – hold a keys.KEYS key; a repeat only refreshes its timer
key_up(name)         – release a held key (the _tick watchdog also releases
                        keys not refreshed for _KEY_HOLD_TIMEOUT)
release_all()        – release every held input (Ctrl, mouse button, held
                        keys, laser, pending motion/scroll/fling); called on
                        client disconnect and on server shutdown
shutdown()           – stop the background movement loop
"""

import ctypes
import ctypes.wintypes
import math
import threading
import time
from typing import Callable, Optional

import pyautogui
import keyboard

import config
from server import keys as key_input
from server.foreground import foreground_app
from utils.logger import get_logger

# Configure pyautogui for minimum latency
pyautogui.FAILSAFE = config.PYAUTOGUI_FAILSAFE
pyautogui.PAUSE = 0

# ── Win32 mouse_event wrappers for lowest-latency input ───────────────────────
_MOUSEEVENTF_MOVE = 0x0001
_MOUSEEVENTF_WHEEL = 0x0800
_MOUSEEVENTF_HWHEEL = 0x1000

# One wheel notch. mouse_event's dwData is passed raw and unmultiplied, so
# sub-notch deltas are legal and give high-resolution ("precision") scrolling
# in apps that honour them.
WHEEL_DELTA = 120

# ── Pinch-zoom tuning ─────────────────────────────────────────────────────────
# Accumulated log2(scale) per emitted wheel notch. 0.10 ≈ 7% per step, which
# lines up with the zoom steps browsers use for Ctrl+wheel.
_ZOOM_STEP = 0.10

# If no zoom update arrives for this long, release Ctrl. Guards against a
# client that drops mid-pinch leaving Ctrl held down.
_ZOOM_IDLE_TIMEOUT = 0.4

# ── Presentation ──────────────────────────────────────────────────────────────
PRESENT_ACTIONS = frozenset({"next", "prev", "start", "end", "black"})

# Most keys one {"type":"hotkey"} packet may press together.
HOTKEY_MAX_KEYS = 4

# A held key ({"type":"key_down"}) not refreshed for this long is released.
# The phone re-sends key_down every 0.5 s while a finger is down, so this only
# fires when the phone has gone quiet (Wi-Fi drop, crash) — long before the
# old socket's 30–50 s TCP timeout would run the disconnect guard.
_KEY_HOLD_TIMEOUT = 1.5
# Arrows, Esc and B behave the same in PowerPoint and Google Slides. "start"
# is absent: its key depends on the foreground app (see present()).
_PRESENT_KEYS = {"next": "right", "prev": "left", "end": "esc", "black": "b"}


def _raw_move(dx: int, dy: int) -> None:
    """Apply a relative mouse move using Win32 mouse_event (no pyautogui overhead)."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_MOVE, dx, dy, 0, 0)


def _raw_scroll(delta: int) -> None:
    """Vertical wheel. `delta` is in 1/120-notch units; +120 scrolls the view up."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_WHEEL, 0, 0, delta, 0)


def _raw_hscroll(delta: int) -> None:
    """Horizontal wheel. `delta` is in 1/120-notch units; +120 scrolls the view right."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_HWHEEL, 0, 0, delta, 0)


class ActionExecutor:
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

        # ── Pinch-zoom (Ctrl held for the gesture's duration) ──────────────
        # Re-entrant: zoom_update() calls zoom_start() when a start packet
        # was dropped.
        self._zoom_lock = threading.RLock()
        self._zoom_active: bool = False
        self._zoom_accum: float = 0.0
        self._zoom_last_update: float = 0.0
        self._zoom_logging_suppressed: bool = False

        # ── Held keys (gamepad): name -> last key_down, time.monotonic() ───
        # _keys_lock is never held together with _zoom_lock or _move_lock,
        # so it adds no lock-ordering constraint.
        self._keys_lock = threading.Lock()
        self._held: dict[str, float] = {}
        self._keys_logging_suppressed: bool = False

        # ── Laser pointer (drawn by the GUI's overlay, never touched here) ──
        # The GUI sets on_laser_change; headless main.py leaves it None.
        self.on_laser_change: Optional[Callable[[bool], None]] = None
        self._laser_lock = threading.Lock()
        self._laser_on: bool = False
        self._laser_warned: bool = False

        self._move_lock = threading.Lock()
        self._loop_running = True
        self._move_thread = None
        if start_loop:
            self._move_thread = threading.Thread(
                target=self._movement_loop, daemon=True, name="MoveLoop"
            )
            self._move_thread.start()

        self._log.info("ActionExecutor ready (120 FPS move loop active.)")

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
        # Watchdog: a client that vanished mid-pinch must not leave Ctrl held.
        # Must stay outside the `with self._move_lock:` block below: zoom_end()
        # acquires _zoom_lock, and release_all() takes _zoom_lock (via zoom_end())
        # before _move_lock. Taking _move_lock first here would invert that lock
        # order and risk deadlock.
        if self._zoom_active and (
            time.monotonic() - self._zoom_last_update
        ) > _ZOOM_IDLE_TIMEOUT:
            if not self._zoom_logging_suppressed:
                self._log.warning("Zoom idle past %.1fs — releasing Ctrl", _ZOOM_IDLE_TIMEOUT)
            self.zoom_end()

        # Same rule for held keys: release any the phone stopped refreshing.
        # Also outside _move_lock (it takes _keys_lock).
        if self._held:
            self._release_stale_keys()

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

    # ── Cursor ──────────────────────────────────────────────────────────────

    def move(self, dx: float, dy: float) -> None:
        """Accumulate float delta; the 120 FPS loop applies it smoothly."""
        with self._move_lock:
            self._pending_dx += dx * self.sensitivity
            self._pending_dy += dy * self.sensitivity

    # ── Click ────────────────────────────────────────────────────────────────

    def click(self, button: str) -> None:
        try:
            b = button.upper()
            if b == "DOUBLE":
                pyautogui.doubleClick()
            else:
                pyautogui.click(button="left" if b == "LEFT" else "right")
        except Exception as exc:
            self._log.error("click(%s) failed: %s", button, exc)

    # ── Scroll ───────────────────────────────────────────────────────────────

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

    # ── Pinch-zoom ───────────────────────────────────────────────────────────

    def zoom_start(self) -> None:
        """Press and hold Ctrl so subsequent wheel notches read as zoom."""
        with self._zoom_lock:
            self._zoom_last_update = time.monotonic()
            if self._zoom_active:
                return
            self._zoom_logging_suppressed = False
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
        if not (scale > 0.0):   # rejects <= 0.0 and NaN (all comparisons with NaN are False)
            return
        with self._zoom_lock:
            if not self._zoom_active:
                self.zoom_start()
                if not self._zoom_active:
                    # zoom_start() failed to press Ctrl (logged there) — do not
                    # emit wheel notches without the modifier held, or a failed
                    # zoom silently turns into unwanted page scrolling.
                    return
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
        """Release Ctrl. Safe to call when no zoom is active.

        Only clears _zoom_active on a successful release. If the release
        raises, Ctrl may still be physically held, so _zoom_active stays True
        and _zoom_last_update stays stale — the watchdog's next tick (and any
        later explicit zoom_end()/release_all() call) will retry the release
        rather than silently giving up on a stuck Ctrl.
        """
        with self._zoom_lock:
            if not self._zoom_active:
                return
            try:
                keyboard.release("ctrl")
                self._zoom_active = False
                self._zoom_logging_suppressed = False
            except Exception as exc:
                if not self._zoom_logging_suppressed:
                    self._log.error("zoom_end() failed: %s", exc)
                self._zoom_logging_suppressed = True
            finally:
                self._zoom_accum = 0.0

    # ── Keyboard ─────────────────────────────────────────────────────────────

    def key(self, text: str) -> None:
        """Type a string of arbitrary text."""
        try:
            # typewrite handles printable ASCII; for unicode use pyperclip+paste
            pyautogui.typewrite(text, interval=0.02)
        except Exception as exc:
            self._log.error("key(%r) failed: %s", text, exc)

    def enter(self) -> None:
        try:
            pyautogui.press("enter")
        except Exception as exc:
            self._log.error("enter() failed: %s", exc)

    def backspace(self) -> None:
        try:
            pyautogui.press("backspace")
        except Exception as exc:
            self._log.error("backspace() failed: %s", exc)

    # ── System shortcuts ─────────────────────────────────────────────────────

    def alt_tab(self) -> None:
        try:
            pyautogui.hotkey("alt", "tab")
        except Exception as exc:
            self._log.error("alt_tab() failed: %s", exc)

    def win_d(self) -> None:
        try:
            pyautogui.hotkey("win", "d")
        except Exception as exc:
            self._log.error("win_d() failed: %s", exc)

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

    # ── Media / Volume ───────────────────────────────────────────────────────

    def volume_up(self) -> None:
        try:
            keyboard.press_and_release("volume up")
        except Exception as exc:
            self._log.error("volume_up() failed: %s", exc)

    def volume_down(self) -> None:
        try:
            keyboard.press_and_release("volume down")
        except Exception as exc:
            self._log.error("volume_down() failed: %s", exc)

    def mute(self) -> None:
        try:
            keyboard.press_and_release("volume mute")
        except Exception as exc:
            self._log.error("mute() failed: %s", exc)

    def media_play_pause(self) -> None:
        self._media_key("play/pause media")

    def media_next(self) -> None:
        self._media_key("next track")

    def media_prev(self) -> None:
        self._media_key("previous track")

    def media_stop(self) -> None:
        self._media_key("stop media")

    def _media_key(self, key: str) -> None:
        try:
            keyboard.press_and_release(key)
        except Exception as exc:
            self._log.error("media key %r failed: %s", key, exc)

    # ── Hotkeys ──────────────────────────────────────────────────────────────

    def hotkey(self, names: list[str]) -> None:
        """Press ``names`` together and release them (names from keys.KEYS)."""
        try:
            key_input.combo(names)
        except Exception as exc:
            self._log.error("hotkey(%r) failed: %s", names, exc)

    # ── Drag ─────────────────────────────────────────────────────────────────

    def drag_start(self) -> None:
        try:
            pyautogui.mouseDown()
            self._dragging = True
        except Exception as exc:
            self._log.error("drag_start() failed: %s", exc)

    def drag_end(self) -> None:
        try:
            pyautogui.mouseUp()
            self._dragging = False
        except Exception as exc:
            self._log.error("drag_end() failed: %s", exc)

    # ── Presentation ─────────────────────────────────────────────────────────

    def present(self, action: str) -> None:
        """Press the slide-control key for ``action`` (see PRESENT_ACTIONS)."""
        try:
            if action == "start":
                try:
                    app = foreground_app()
                except Exception:
                    app = "other"
                # F5 in a browser reloads the tab; Google Slides presents on Ctrl+F5.
                if app == "slides":
                    pyautogui.hotkey("ctrl", "f5")
                else:
                    pyautogui.press("f5")
                return
            key = _PRESENT_KEYS.get(action)
            if key is None:
                self._log.warning("Unknown present action: %r", action)
                return
            pyautogui.press(key)
        except Exception as exc:
            self._log.error("present(%r) failed: %s", action, exc)

    @property
    def laser_on(self) -> bool:
        return self._laser_on

    def set_laser(self, on: bool) -> None:
        """Record the laser flag and tell the GUI's overlay when it changes.

        The callback runs outside the lock: it only re-emits a Qt signal, but
        nothing a callback does should be able to deadlock the executor.
        """
        with self._laser_lock:
            if on == self._laser_on:
                return
            self._laser_on = on
            callback = self.on_laser_change
            warn = callback is None and on and not self._laser_warned
            if warn:
                self._laser_warned = True
        if warn:
            self._log.warning("Laser pointer requested, but the laser overlay "
                              "is not available (headless server).")
        if callback is not None:
            try:
                callback(on)
            except Exception as exc:
                self._log.error("on_laser_change(%r) failed: %s", on, exc)

    # ── Lifecycle ────────────────────────────────────────────────────────────

    # ── Held keys (gamepad) ──────────────────────────────────────────────────

    def key_down(self, name: str) -> None:
        """Press and hold ``name`` (from keys.KEYS). If it is already held,
        only refresh its timer — a heartbeat must never re-press a key."""
        with self._keys_lock:
            if name in self._held:
                self._held[name] = time.monotonic()
                return
            try:
                key_input.press(name)
            except Exception as exc:
                self._log.error("key_down(%r) failed: %s", name, exc)
                return
            self._held[name] = time.monotonic()

    def key_up(self, name: str) -> None:
        """Release a held key. A key that isn't held is ignored."""
        with self._keys_lock:
            if name in self._held:
                self._release_held(name)

    def _release_held(self, name: str) -> None:
        """Release one held key. Caller holds _keys_lock.

        On failure the key stays in _held with a timestamp of -inf, so the
        next tick's watchdog retries it. The retry is unbounded but logged
        once per stuck episode (as with zoom), or a persistent failure would
        flood the log at 120 Hz.
        """
        try:
            key_input.release(name)
        except Exception as exc:
            self._held[name] = float("-inf")
            if not self._keys_logging_suppressed:
                self._log.error("Releasing key %r failed: %s (retrying)", name, exc)
                self._keys_logging_suppressed = True
            return
        del self._held[name]
        self._keys_logging_suppressed = False

    def _release_stale_keys(self) -> None:
        """Watchdog: release keys not refreshed for _KEY_HOLD_TIMEOUT."""
        now = time.monotonic()
        with self._keys_lock:
            for name, t in list(self._held.items()):
                if now - t > _KEY_HOLD_TIMEOUT:
                    if t != float("-inf"):
                        self._log.info(
                            "Key %r not refreshed for %.1fs — releasing",
                            name, _KEY_HOLD_TIMEOUT)
                    self._release_held(name)

    def _release_all_keys(self) -> None:
        with self._keys_lock:
            for name in list(self._held):
                self._release_held(name)

    def release_all(self, keep_device_state: bool = False) -> None:
        """Release every held input. Called when a client disconnects.

        ``keep_device_state=True`` keeps the laser on and held keys down: the
        disconnecting socket was a stale one from a phone that has already
        reconnected, and the live session still wants both. Keys it is no
        longer refreshing are released by the _tick watchdog anyway.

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
        if not keep_device_state:
            self._release_all_keys()  # a dropped phone must not strand a key
            self.set_laser(False)     # ...or leave the dot on screen
        self._log.info("All held inputs released.")

    def shutdown(self) -> None:
        """Stop the background movement loop (call on server exit)."""
        self._loop_running = False
