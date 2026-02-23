# ─────────────────────────────────────────────
# server/command_parser.py  –  Protocol decoder
# ─────────────────────────────────────────────
"""
CommandParser parses the plain-text command protocol and
dispatches each command to the appropriate ActionExecutor method.

Protocol format
---------------
Each message is a single UTF-8 line terminated with '\\n'.

  MOVE:<dx>:<dy>      – relative cursor move  (floats, sub-pixel precision)
  CLICK:<LEFT|RIGHT>  – mouse click
  SCROLL:<value>      – scroll delta           (float, positive = up, cancels fling)
  SCROLL_FLING:<vel>  – start scroll inertia   (float per-tick velocity, positive = up)
  KEY:<text>          – type text
  ALT_TAB             – Alt+Tab
  WIN_D               – Win+D
  ENTER               – Enter key
  BACKSPACE           – Backspace key
  VOLUME_UP           – volume +
  VOLUME_DOWN         – volume -
  MUTE                – toggle mute
  DRAG_START          – hold left mouse button
  DRAG_END            – release left mouse button

Design notes
------------
* Unknown commands log a warning but do NOT raise.
* Malformed arguments log an error but do NOT raise.
* All string parsing is performed here; ActionExecutor only
  receives correctly typed Python values.
"""

from __future__ import annotations

from typing import Callable

from server.action_executor import ActionExecutor
from utils.logger import get_logger


class CommandParser:
    def __init__(self, executor: ActionExecutor) -> None:
        self._executor = executor
        self._log = get_logger(self.__class__.__name__)

        # Dispatch table: command_name → handler(parts: list[str])
        ex = self._executor
        self._handlers: dict[str, Callable[[list[str]], None]] = {
            "MOVE":        self._handle_move,
            "CLICK":       self._handle_click,
            "SCROLL":      self._handle_scroll,
            "SCROLL_FLING": self._handle_scroll_fling,
            "KEY":         self._handle_key,
            "ALT_TAB":     lambda _: ex.alt_tab(),
            "WIN_D":       lambda _: ex.win_d(),
            "ENTER":       lambda _: ex.enter(),
            "BACKSPACE":   lambda _: ex.backspace(),
            "VOLUME_UP":   lambda _: ex.volume_up(),
            "VOLUME_DOWN": lambda _: ex.volume_down(),
            "MUTE":        lambda _: ex.mute(),
            "DRAG_START":  lambda _: ex.drag_start(),
            "DRAG_END":    lambda _: ex.drag_end(),
        }

        self._log.info("CommandParser ready. Registered %d commands.", len(self._handlers))

    # ── Public API ───────────────────────────────────────────────────────────

    def parse_and_execute(self, raw: str) -> None:
        """Parse a single raw command string and execute it."""
        raw = raw.strip()
        if not raw:
            return

        try:
            # Split at most once per extra segment (KEY text may contain ':')
            parts = raw.split(":", 2)
            cmd = parts[0].upper()

            handler = self._handlers.get(cmd)
            if handler is None:
                self._log.warning("Unknown command: %r", cmd)
                return

            handler(parts[1:])

        except (ValueError, IndexError) as exc:
            self._log.error("Argument error for %r: %s", raw, exc)
        except Exception as exc:
            self._log.error("Unexpected parse error for %r: %s", raw, exc)

    # ── Private handlers ──────────────────────────────────────────────────────

    def _handle_move(self, args: list[str]) -> None:
        if len(args) < 2:
            raise ValueError("MOVE requires <dx> and <dy>")
        dx = float(args[0])
        dy = float(args[1])
        self._executor.move(dx, dy)

    def _handle_click(self, args: list[str]) -> None:
        if not args:
            raise ValueError("CLICK requires <LEFT|RIGHT>")
        self._executor.click(args[0])

    def _handle_scroll(self, args: list[str]) -> None:
        if not args:
            raise ValueError("SCROLL requires <value>")
        self._executor.scroll(float(args[0]))

    def _handle_scroll_fling(self, args: list[str]) -> None:
        if not args:
            raise ValueError("SCROLL_FLING requires <velocity>")
        self._executor.scroll_fling(float(args[0]))

    def _handle_key(self, args: list[str]) -> None:
        if not args:
            raise ValueError("KEY requires <text>")
        self._executor.key(args[0])
