# ─────────────────────────────────────────────
# server/action_executor.py  –  OS action layer
# ─────────────────────────────────────────────
"""
ActionExecutor wraps every OS interaction in its own method.
All methods are guarded with try/except so a single bad call
never brings down the server.

Supported actions
-----------------
move(dx, dy)       – relative cursor movement
click(button)      – left / right click
scroll(value)      – vertical scroll delta  (float, positive = up; cancels fling)
scroll_fling(vel)  – start scroll inertia   (float per-tick velocity, server decays at 60 Hz)
key(text)          – type arbitrary text
enter()            – press Enter
backspace()        – press Backspace
alt_tab()          – Alt + Tab (app switcher)
win_d()            – Win + D  (show desktop)
volume_up()        – media volume up
volume_down()      – media volume down
mute()             – media mute toggle
drag_start()       – hold primary mouse button
drag_end()         – release primary mouse button
"""

import ctypes
import ctypes.wintypes
import threading
import time

import pyautogui
import keyboard

import config
from utils.logger import get_logger

# Configure pyautogui for minimum latency
pyautogui.FAILSAFE = config.PYAUTOGUI_FAILSAFE
pyautogui.PAUSE = 0

# ── Win32 mouse_event wrapper for lowest-latency relative moves ───────────────
_MOUSEEVENTF_MOVE = 0x0001

def _raw_move(dx: int, dy: int) -> None:
    """Apply a relative mouse move using Win32 mouse_event (no pyautogui overhead)."""
    ctypes.windll.user32.mouse_event(_MOUSEEVENTF_MOVE, dx, dy, 0, 0)


class ActionExecutor:
    def __init__(self) -> None:
        self._log = get_logger(self.__class__.__name__)
        self._dragging: bool = False
        # Adjustable sensitivity multiplier – can be updated live from the GUI
        self.sensitivity: float = 1.0

        # ── 60 FPS smooth movement loop ────────────────────────────────────
        # Incoming MOVE commands accumulate here; the loop drains them at 60 Hz.
        self._pending_dx: float = 0.0
        self._pending_dy: float = 0.0
        # Scroll accumulation and fling inertia (same loop, same lock)
        self._pending_scroll: float = 0.0
        self._scroll_velocity: float = 0.0   # per-tick fling; decays at 60 Hz
        self._scroll_friction: float = 0.975
        self._scroll_min_velocity: float = 0.5
        self._move_lock = threading.Lock()
        self._loop_running = True
        self._move_thread = threading.Thread(
            target=self._movement_loop, daemon=True, name="MoveLoop"
        )
        self._move_thread.start()

        self._log.info("ActionExecutor ready (120 FPS move loop active.)")

    def _movement_loop(self) -> None:
        """Drain accumulated move/scroll deltas at ~120 FPS with sub-unit precision."""
        interval = 1.0 / 120
        accum_x: float = 0.0
        accum_y: float = 0.0
        accum_scroll: float = 0.0
        while self._loop_running:
            t0 = time.perf_counter()

            with self._move_lock:
                accum_x += self._pending_dx
                accum_y += self._pending_dy
                self._pending_dx = 0.0
                self._pending_dy = 0.0
                # Scroll: drain pending delta + step fling inertia
                accum_scroll += self._pending_scroll
                self._pending_scroll = 0.0
                self._scroll_velocity *= self._scroll_friction
                if abs(self._scroll_velocity) < self._scroll_min_velocity:
                    self._scroll_velocity = 0.0
                accum_scroll += self._scroll_velocity

            move_x = int(accum_x)
            move_y = int(accum_y)
            accum_x -= move_x   # keep sub-pixel remainder
            accum_y -= move_y

            if move_x != 0 or move_y != 0:
                try:
                    _raw_move(move_x, move_y)
                except Exception as exc:
                    self._log.error("_movement_loop move failed: %s", exc)

            scroll_ticks = int(accum_scroll)
            accum_scroll -= scroll_ticks   # keep sub-unit remainder
            if scroll_ticks != 0:
                try:
                    pyautogui.scroll(scroll_ticks)
                except Exception as exc:
                    self._log.error("_movement_loop scroll failed: %s", exc)

            elapsed = time.perf_counter() - t0
            sleep_t = interval - elapsed
            if sleep_t > 0:
                time.sleep(sleep_t)

    # ── Cursor ──────────────────────────────────────────────────────────────

    def move(self, dx: float, dy: float) -> None:
        """Accumulate float delta; the 60 FPS loop applies it smoothly."""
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

    def scroll(self, value: float) -> None:
        """Accumulate scroll delta; the 60 FPS loop dispatches with sub-unit precision.
        Calling this also cancels any active fling inertia (finger is touching)."""
        with self._move_lock:
            self._pending_scroll += value
            self._scroll_velocity = 0.0  # active touch overrides inertia

    def scroll_fling(self, velocity: float) -> None:
        """Start scroll inertia at the given per-tick velocity; decays at 60 FPS."""
        with self._move_lock:
            self._scroll_velocity = velocity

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

    # ── Lifecycle ────────────────────────────────────────────────────────────

    def shutdown(self) -> None:
        """Stop the background movement loop (call on server exit)."""
        self._loop_running = False
