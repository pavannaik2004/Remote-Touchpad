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
