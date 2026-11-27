# ─────────────────────────────────────────────────────────────────
# server/clipboard.py  –  Windows clipboard access for the Clipboard tab
# ─────────────────────────────────────────────────────────────────
"""
ClipboardService answers ``clipboard_get`` / ``clipboard_set`` and pushes PC
clipboard changes to every session that asked to ``clipboard_watch``.

Threading
---------
All clipboard work runs on ONE daemon worker thread fed by a job queue.
``get``/``set``/``watch``/``drop`` only enqueue, so the asyncio loop never
waits on ``OpenClipboard`` (another app can hold it open), and our own calls
never contend with each other. Watcher state (``_watchers``, ``_last_seq``)
is touched only on the worker, so it needs no lock.

While at least one session watches, the worker wakes every POLL_INTERVAL and
compares ``GetClipboardSequenceNumber`` with the last one it saw; otherwise it
sleeps on the queue. After a ``set``, and when the first watcher arrives, the
current sequence number is recorded as seen, so the phone's own text and the
clipboard that was already there are not pushed back.

Frames
------
  S→C {"type":"clipboard","text":<str>,"truncated":<bool>}

Text travels with ``\\n`` line ends (Windows gets ``\\r\\n``), and every frame is
cut to CLIPBOARD_MAX_FRAME encoded bytes, the WebSocket ``max_size``.

Logs carry lengths only, never clipboard content.
"""

from __future__ import annotations

import json
import queue
import threading
import time
from typing import Any, Callable, Optional

from utils.logger import get_logger

CLIPBOARD_MAX_FRAME = 65_536
POLL_INTERVAL = 0.5
_OPEN_ATTEMPTS = 5
_OPEN_RETRY_DELAY = 0.02

_log = get_logger("Clipboard")


class ClipboardBusy(Exception):
    """Another application kept the clipboard open through every retry."""


# ── OS calls (tests monkeypatch these three) ──────────────────────────────────

def _open(owner: Optional[int] = None) -> None:
    import win32clipboard
    for attempt in range(_OPEN_ATTEMPTS):
        try:
            win32clipboard.OpenClipboard(owner)
            return
        except Exception:
            if attempt + 1 < _OPEN_ATTEMPTS:
                time.sleep(_OPEN_RETRY_DELAY)
    raise ClipboardBusy()


def _read_text() -> Optional[str]:
    """The clipboard's Unicode text, or None when it holds no text."""
    import win32clipboard
    import win32con
    _open()
    try:
        if not win32clipboard.IsClipboardFormatAvailable(win32con.CF_UNICODETEXT):
            return None
        data = win32clipboard.GetClipboardData(win32con.CF_UNICODETEXT)
        return data if isinstance(data, str) else None
    finally:
        win32clipboard.CloseClipboard()


def _write_text(text: str) -> None:
    """Replace the clipboard with ``text``.

    The clipboard is owned through a message-only window made for this one
    write: with a NULL owner ``SetClipboardData`` can fail, and a window that
    outlived the write on a thread pumping no messages would hang the next
    app's ``EmptyClipboard`` (it sends WM_DESTROYCLIPBOARD to the owner).
    """
    import win32clipboard
    import win32con
    import win32gui
    hwnd = win32gui.CreateWindowEx(
        0, "STATIC", None, 0, 0, 0, 0, 0, win32con.HWND_MESSAGE, 0, 0, None)
    try:
        _open(hwnd)
        try:
            win32clipboard.EmptyClipboard()
            win32clipboard.SetClipboardText(text, win32con.CF_UNICODETEXT)
        finally:
            win32clipboard.CloseClipboard()
    finally:
        win32gui.DestroyWindow(hwnd)


def _sequence() -> int:
    import win32clipboard
    return int(win32clipboard.GetClipboardSequenceNumber())


# ── Text helpers ──────────────────────────────────────────────────────────────

def to_windows(text: str) -> str:
    """Lone ``\\n`` → ``\\r\\n``; existing ``\\r\\n`` is left alone."""
    return text.replace("\r\n", "\n").replace("\n", "\r\n")


def from_windows(text: str) -> str:
    return text.replace("\r\n", "\n")


def _frame_size(text: str) -> int:
    return len(json.dumps(
        {"type": "clipboard", "text": text, "truncated": True}).encode())


def fit_text(text: str, max_frame: int = CLIPBOARD_MAX_FRAME) -> tuple[str, bool]:
    """The longest prefix of ``text`` whose ``clipboard`` frame fits
    ``max_frame`` bytes, and whether anything was cut.

    Measured on the encoded frame, not characters: ``json.dumps`` turns each
    non-ASCII character into a 6-byte ``\\uXXXX`` (12 for an emoji)."""
    if _frame_size(text) <= max_frame:
        return text, False
    # Every character encodes to at least one byte, so no longer prefix fits.
    lo, hi = 0, min(len(text), max_frame)
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if _frame_size(text[:mid]) <= max_frame:
            lo = mid
        else:
            hi = mid - 1
    return text[:lo], True


# ── Service ───────────────────────────────────────────────────────────────────

_STOP = object()


class ClipboardService:
    """See the module docstring. ``session`` is anything with ``send(dict)``.

    ``start_thread=False`` builds a service with no worker; tests then call
    ``run_pending()`` and ``poll()`` to drive it one step at a time.
    """

    def __init__(self, start_thread: bool = True) -> None:
        self._jobs: "queue.Queue[Any]" = queue.Queue()
        self._watchers: set[Any] = set()
        self._last_seq: Optional[int] = None
        self._poll_failing = False
        self._thread: Optional[threading.Thread] = None
        if start_thread:
            self._thread = threading.Thread(
                target=self._run, daemon=True, name="ClipboardWorker")
            self._thread.start()

    # ── Public API: safe from any thread, never blocks ────────────────────────

    def get(self, session: Any) -> None:
        self._enqueue(self._do_get, session)

    def set(self, text: str) -> None:
        self._enqueue(self._do_set, text)

    def watch(self, session: Any, on: bool) -> None:
        self._enqueue(self._do_watch, session, on)

    def drop(self, session: Any) -> None:
        self._enqueue(self._do_watch, session, False)

    def shutdown(self) -> None:
        self._jobs.put(_STOP)
        if self._thread is not None:
            self._thread.join(timeout=2)

    # ── Test hooks / worker steps ─────────────────────────────────────────────

    def run_pending(self) -> None:
        """Run every queued job on the calling thread."""
        while True:
            try:
                job = self._jobs.get_nowait()
            except queue.Empty:
                return
            if job is _STOP:
                return
            self._run_job(job)

    def poll(self) -> None:
        """Push the clipboard to the watchers if it changed since last seen."""
        if not self._watchers:
            return
        try:
            seq = _sequence()
            if seq == self._last_seq:
                return
            text = _read_text()
        except Exception as exc:
            # _last_seq is left alone, so the next poll tries again.
            if not self._poll_failing:
                _log.warning("Clipboard poll failed (%s); retrying",
                             type(exc).__name__)
            self._poll_failing = True
            return
        self._poll_failing = False
        self._last_seq = seq
        if not text:
            return  # empty, or not text (an image, files)
        msg = self._frame(text)
        for session in list(self._watchers):
            session.send(msg)

    # ── Internals ─────────────────────────────────────────────────────────────

    def _enqueue(self, fn: Callable[..., None], *args: Any) -> None:
        self._jobs.put((fn, args))

    def _run(self) -> None:
        while True:
            timeout = POLL_INTERVAL if self._watchers else None
            try:
                job = self._jobs.get(timeout=timeout)
            except queue.Empty:
                job = None
            if job is _STOP:
                return
            if job is not None:
                self._run_job(job)
            self.poll()

    def _run_job(self, job: Any) -> None:
        fn, args = job
        try:
            fn(*args)
        except Exception as exc:
            _log.error("Clipboard %s failed: %s", fn.__name__, type(exc).__name__)

    def _frame(self, text: str) -> dict:
        text = from_windows(text)
        fitted, cut = fit_text(text)
        if cut:
            _log.info("Clipboard text truncated from %d to %d characters",
                      len(text), len(fitted))
        return {"type": "clipboard", "text": fitted, "truncated": cut}

    def _do_get(self, session: Any) -> None:
        try:
            text = _read_text()
        except Exception as exc:
            _log.warning("Clipboard read failed: %s", type(exc).__name__)
            text = None
        session.send(self._frame(text or ""))

    def _do_set(self, text: str) -> None:
        _write_text(to_windows(text))
        self._last_seq = _sequence()
        _log.info("Clipboard set from phone (%d characters)", len(text))

    def _do_watch(self, session: Any, on: bool) -> None:
        if on:
            if not self._watchers:
                self._last_seq = _sequence()
            self._watchers.add(session)
        else:
            self._watchers.discard(session)
