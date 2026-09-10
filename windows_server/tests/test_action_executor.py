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
