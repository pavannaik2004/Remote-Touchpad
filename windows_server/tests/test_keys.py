"""Unit tests for server.keys — the key table and SendInput injection.

`_send` is the single OS call; tests replace it with a recorder, so nothing
is ever typed on the machine running the tests. Scan codes come from the real
MapVirtualKeyW, which has no side effects.
"""
import ctypes

import pytest

from server import keys

# Written out literally on purpose. flutter_app/test/server_keys.dart holds
# the same list: renaming a key on either side must fail a test.
PHONE_COPY = {
    *"abcdefghijklmnopqrstuvwxyz",
    *"0123456789",
    *(f"f{i}" for i in range(1, 13)),
    "left", "up", "right", "down",
    "pgup", "pgdn", "end", "home",
    "insert", "delete", "printscreen", "win",
    "backspace", "tab", "enter", "esc", "space",
    "shift", "ctrl", "alt",
    "`", "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/",
    *(f"num{i}" for i in range(10)),
    "multiply", "add", "subtract", "decimal", "divide",
}


@pytest.fixture
def sent(monkeypatch):
    calls = []
    monkeypatch.setattr(keys, "_send", lambda vk, scan, flags: calls.append((vk, scan, flags)))
    return calls


def test_table_matches_the_phone_copy():
    assert set(keys.KEYS) == PHONE_COPY


def test_arrow_is_extended_with_a_scan_code(sent):
    keys.press("up")
    keys.release("up")
    (vk1, scan1, f1), (vk2, scan2, f2) = sent
    assert vk1 == vk2 == 0x26
    assert scan1 == scan2 != 0
    assert f1 == keys.KEYEVENTF_EXTENDEDKEY
    assert f2 == keys.KEYEVENTF_EXTENDEDKEY | keys.KEYEVENTF_KEYUP


def test_letter_is_not_extended(sent):
    keys.press("a")
    assert len(sent) == 1
    vk, scan, flags = sent[0]
    assert (vk, flags) == (0x41, 0)
    assert scan != 0


def test_combo_presses_in_order_and_releases_in_reverse(sent):
    keys.combo(["ctrl", "shift", "esc"])
    assert [(vk, f & keys.KEYEVENTF_KEYUP) for vk, _, f in sent] == [
        (0xA2, 0), (0xA0, 0), (0x1B, 0),
        (0x1B, 2), (0xA0, 2), (0xA2, 2),
    ]


def test_combo_releases_what_it_pressed_when_a_press_fails(monkeypatch):
    calls = []

    def flaky(vk, scan, flags):
        if vk == 0x1B and not flags & keys.KEYEVENTF_KEYUP:
            raise OSError("SendInput injected nothing")
        calls.append((vk, flags & keys.KEYEVENTF_KEYUP))

    monkeypatch.setattr(keys, "_send", flaky)
    with pytest.raises(OSError):
        keys.combo(["ctrl", "shift", "esc"])
    assert calls == [(0xA2, 0), (0xA0, 0), (0xA0, 2), (0xA2, 2)]


def test_unknown_name_raises_keyerror(sent):
    with pytest.raises(KeyError):
        keys.press("sleep")
    assert sent == []


def test_input_struct_has_the_win32_size():
    expected = 40 if ctypes.sizeof(ctypes.c_void_p) == 8 else 28
    assert ctypes.sizeof(keys._INPUT) == expected
