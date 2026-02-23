# ─────────────────────────────────────────────────────────────────
# gui/log_handler.py  –  Thread-safe logging → tkinter Text widget
# ─────────────────────────────────────────────────────────────────
"""
TkLogHandler forwards Python log records to a tkinter Text widget.

Because the server runs on a background thread and tkinter is
NOT thread-safe, all widget mutations are scheduled with
`widget.after(...)` so they execute on the main (GUI) thread.

Records are BATCHED — background threads push into a queue and a
single periodic flush (every FLUSH_MS ms) drains it. This prevents
flooding the Tk event queue when hundreds of records arrive quickly
(e.g. rapid MOVE commands or noisy library DEBUG output).

Color tags registered on the widget:
  INFO     → soft green
  WARNING  → amber
  ERROR    → red
  CRITICAL → bright red + bold
"""

from __future__ import annotations

import logging
import queue
import tkinter as tk


FLUSH_MS = 100          # flush interval in milliseconds
GUI_LEVEL = logging.INFO  # minimum level shown in the console widget


# Level → (tag_name, foreground_hex)
_LEVEL_TAGS: dict[int, tuple[str, str]] = {
    logging.DEBUG:    ("tag_debug",    "#6a9fb5"),
    logging.INFO:     ("tag_info",     "#a8d8a8"),
    logging.WARNING:  ("tag_warning",  "#e6b84f"),
    logging.ERROR:    ("tag_error",    "#e06c75"),
    logging.CRITICAL: ("tag_critical", "#ff4f4f"),
}


class TkLogHandler(logging.Handler):
    """
    A logging.Handler that appends records to a tkinter Text widget.

    Records are queued from any thread and flushed to the widget on
    the main thread every FLUSH_MS milliseconds.
    """

    def __init__(self, widget: tk.Text, max_lines: int = 500) -> None:
        super().__init__(level=GUI_LEVEL)
        self._widget    = widget
        self._max_lines = max_lines
        self._queue: queue.SimpleQueue[tuple[str, str]] = queue.SimpleQueue()
        self._register_tags()
        self._schedule_flush()

    # ── Setup ────────────────────────────────────────────────────────────────

    def _register_tags(self) -> None:
        for _, (tag, color) in _LEVEL_TAGS.items():
            self._widget.tag_configure(tag, foreground=color)
        self._widget.tag_configure(
            "tag_critical", foreground="#ff4f4f", font=("Consolas", 9, "bold")
        )

    # ── Handler interface ────────────────────────────────────────────────────

    def emit(self, record: logging.LogRecord) -> None:
        """Called from any thread — just enqueue, never touch the widget."""
        try:
            msg = self.format(record)
            tag, _ = _LEVEL_TAGS.get(record.levelno, ("tag_info", "#a8d8a8"))
            self._queue.put_nowait((msg, tag))
        except Exception:
            self.handleError(record)

    # ── Periodic flush ───────────────────────────────────────────────────────

    def _schedule_flush(self) -> None:
        """Reschedule the flush loop — runs only on the main thread."""
        self._widget.after(FLUSH_MS, self._flush)

    def _flush(self) -> None:
        """Drain the queue and write all pending lines to the widget at once."""
        lines: list[tuple[str, str]] = []
        try:
            while True:
                lines.append(self._queue.get_nowait())
        except queue.Empty:
            pass

        if lines:
            self._widget.configure(state=tk.NORMAL)

            # Trim to keep within max_lines
            current = int(self._widget.index("end-1c").split(".")[0])
            excess = (current + len(lines)) - self._max_lines
            if excess > 0:
                self._widget.delete("1.0", f"{excess + 1}.0")

            for msg, tag in lines:
                self._widget.insert(tk.END, msg + "\n", tag)

            self._widget.see(tk.END)
            self._widget.configure(state=tk.DISABLED)

        self._schedule_flush()
