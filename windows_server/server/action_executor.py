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
scroll(value)      – vertical scroll (positive = up)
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

import pyautogui
import keyboard

import config
from utils.logger import get_logger

# Configure pyautogui for minimum latency
pyautogui.FAILSAFE = config.PYAUTOGUI_FAILSAFE
pyautogui.PAUSE = 0


class ActionExecutor:
    def __init__(self) -> None:
        self._log = get_logger(self.__class__.__name__)
        self._dragging: bool = False
        # Adjustable sensitivity multiplier – can be updated live from the GUI
        self.sensitivity: float = 1.0
        self._log.info("ActionExecutor ready.")

    # ── Cursor ──────────────────────────────────────────────────────────────

    def move(self, dx: int, dy: int) -> None:
        try:
            scaled_dx = int(dx * self.sensitivity)
            scaled_dy = int(dy * self.sensitivity)
            pyautogui.moveRel(scaled_dx, scaled_dy, duration=config.MOVE_DURATION)
        except Exception as exc:
            self._log.error("move(%d, %d) failed: %s", dx, dy, exc)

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

    def scroll(self, value: int) -> None:
        try:
            pyautogui.scroll(value)
        except Exception as exc:
            self._log.error("scroll(%d) failed: %s", value, exc)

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
