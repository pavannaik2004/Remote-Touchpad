# ─────────────────────────────────────────────
# server/keys.py  –  key table and SendInput key injection
# ─────────────────────────────────────────────
"""
The keys the phone may press, and how they are pressed.

Why not pyautogui: its keyDown/keyUp call ``keybd_event(vk, 0, ...)`` with a
scan code of 0 and no extended-key flag. Games that read scan codes
(DirectInput, raw input, browser games using ``KeyboardEvent.code``) never
see those keys, and arrows go out as non-extended keys, so Shift+arrow
misbehaves while NumLock is on.

Here every event carries the virtual-key code **and** its scan code, plus
``KEYEVENTF_EXTENDEDKEY`` for extended keys. ``KEYEVENTF_SCANCODE`` is
deliberately *not* used: with it Windows maps the scan code back through the
keyboard layout, so Ctrl+Z would become Ctrl+W on AZERTY.

``KEYS`` is also the protocol's allow-list. It holds one canonical lowercase
name per physical key — no aliases, no shifted characters (``!`` cannot be
held), nothing like Sleep. flutter_app/test/server_keys.dart and
tests/test_keys.py pin the same list.
"""

from __future__ import annotations

import ctypes
import ctypes.wintypes
from typing import Sequence

KEYEVENTF_EXTENDEDKEY = 0x0001
KEYEVENTF_KEYUP = 0x0002
INPUT_KEYBOARD = 1
_MAPVK_VK_TO_VSC = 0


def _table() -> dict[str, tuple[int, bool]]:
    t: dict[str, tuple[int, bool]] = {}
    for i, c in enumerate("abcdefghijklmnopqrstuvwxyz"):
        t[c] = (0x41 + i, False)
    for i in range(10):
        t[str(i)] = (0x30 + i, False)
        t[f"num{i}"] = (0x60 + i, False)
    for i in range(12):
        t[f"f{i + 1}"] = (0x70 + i, False)
    extended = {
        "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28,
        "pgup": 0x21, "pgdn": 0x22, "end": 0x23, "home": 0x24,
        "insert": 0x2D, "delete": 0x2E, "printscreen": 0x2C,
        "win": 0x5B, "divide": 0x6F,
    }
    plain = {
        "backspace": 0x08, "tab": 0x09, "enter": 0x0D, "esc": 0x1B, "space": 0x20,
        "shift": 0xA0, "ctrl": 0xA2, "alt": 0xA4,
        "`": 0xC0, "-": 0xBD, "=": 0xBB, "[": 0xDB, "]": 0xDD, "\\": 0xDC,
        ";": 0xBA, "'": 0xDE, ",": 0xBC, ".": 0xBE, "/": 0xBF,
        "multiply": 0x6A, "add": 0x6B, "subtract": 0x6D, "decimal": 0x6E,
    }
    t.update({k: (vk, True) for k, vk in extended.items()})
    t.update({k: (vk, False) for k, vk in plain.items()})
    return t


KEYS: dict[str, tuple[int, bool]] = _table()


# ── Win32 structures ──────────────────────────────────────────────────────────
# The union must include MOUSEINPUT (the largest member): without it
# sizeof(INPUT) is wrong and SendInput rejects every call.

_ULONG_PTR = ctypes.c_size_t


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", ctypes.wintypes.LONG),
        ("dy", ctypes.wintypes.LONG),
        ("mouseData", ctypes.wintypes.DWORD),
        ("dwFlags", ctypes.wintypes.DWORD),
        ("time", ctypes.wintypes.DWORD),
        ("dwExtraInfo", _ULONG_PTR),
    ]


class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", ctypes.wintypes.WORD),
        ("wScan", ctypes.wintypes.WORD),
        ("dwFlags", ctypes.wintypes.DWORD),
        ("time", ctypes.wintypes.DWORD),
        ("dwExtraInfo", _ULONG_PTR),
    ]


class _INPUTUNION(ctypes.Union):
    _fields_ = [("mi", _MOUSEINPUT), ("ki", _KEYBDINPUT)]


class _INPUT(ctypes.Structure):
    _fields_ = [("type", ctypes.wintypes.DWORD), ("u", _INPUTUNION)]


_user32 = ctypes.WinDLL("user32", use_last_error=True)
_user32.SendInput.argtypes = (ctypes.wintypes.UINT, ctypes.POINTER(_INPUT), ctypes.c_int)
_user32.SendInput.restype = ctypes.wintypes.UINT
_user32.MapVirtualKeyW.argtypes = (ctypes.wintypes.UINT, ctypes.wintypes.UINT)
_user32.MapVirtualKeyW.restype = ctypes.wintypes.UINT


def _send(vk: int, scan: int, flags: int) -> None:
    """Inject one keyboard event. The only OS call in this module."""
    event = _INPUT(type=INPUT_KEYBOARD)
    event.u.ki = _KEYBDINPUT(wVk=vk, wScan=scan, dwFlags=flags, time=0, dwExtraInfo=0)
    if _user32.SendInput(1, ctypes.byref(event), ctypes.sizeof(_INPUT)) != 1:
        raise OSError(f"SendInput injected nothing (error {ctypes.get_last_error()})")


def _event(name: str, up: bool) -> None:
    vk, extended = KEYS[name]
    scan = _user32.MapVirtualKeyW(vk, _MAPVK_VK_TO_VSC)
    flags = (KEYEVENTF_EXTENDEDKEY if extended else 0) | (KEYEVENTF_KEYUP if up else 0)
    _send(vk, scan, flags)


def press(name: str) -> None:
    """Press ``name`` down. KeyError if it isn't in KEYS; OSError on failure."""
    _event(name, up=False)


def release(name: str) -> None:
    """Let ``name`` go. KeyError if it isn't in KEYS; OSError on failure."""
    _event(name, up=True)


def combo(names: Sequence[str]) -> None:
    """Press ``names`` in order, then release them in reverse.

    If a press fails, the keys already down are still released (in reverse)
    before the error is re-raised, so a failed combo never strands a modifier.
    """
    pressed: list[str] = []
    error: BaseException | None = None
    try:
        for name in names:
            press(name)
            pressed.append(name)
    except BaseException as exc:  # re-raised below, after the releases
        error = exc
    for name in reversed(pressed):
        try:
            release(name)
        except BaseException as exc:
            error = error or exc
    if error is not None:
        raise error
