# ─────────────────────────────────────────────
# server/foreground.py  –  which presentation app is in front
# ─────────────────────────────────────────────
"""
Tells the Presentation tab's Start button which key to press.

PowerPoint starts a show with F5, but in a browser F5 reloads the page —
so Google Slides (Ctrl+F5 to present) must be recognised, or Start would
reload the user's deck mid-talk.

``classify`` is pure and unit-tested; ``foreground_app`` asks Win32 and
never raises (any failure reads as "other", which presses plain F5).
"""

from __future__ import annotations

import ctypes
import ntpath
from ctypes import wintypes

_BROWSERS = frozenset({
    "chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "opera.exe",
})
_PROCESS_QUERY_LIMITED_INFORMATION = 0x1000


def classify(process_name: str, title: str) -> str:
    """Return "powerpoint", "slides" or "other" for a window's owner and title."""
    exe = ntpath.basename(process_name or "").lower()
    if exe == "powerpnt.exe":
        return "powerpoint"
    if exe in _BROWSERS and "Google Slides" in (title or ""):
        return "slides"
    return "other"


def foreground_app() -> str:
    """Classify the foreground window. Never raises."""
    try:
        user32 = ctypes.windll.user32
        kernel32 = ctypes.windll.kernel32

        hwnd = user32.GetForegroundWindow()
        if not hwnd:
            return "other"

        length = user32.GetWindowTextLengthW(hwnd)
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        title = buf.value

        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        handle = kernel32.OpenProcess(_PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
        if not handle:
            return classify("", title)
        try:
            size = wintypes.DWORD(1024)
            path = ctypes.create_unicode_buffer(size.value)
            if not kernel32.QueryFullProcessImageNameW(handle, 0, path, ctypes.byref(size)):
                return classify("", title)
            return classify(path.value, title)
        finally:
            kernel32.CloseHandle(handle)
    except Exception:
        return "other"
