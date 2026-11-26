"""Unit tests for ActionExecutor.

Every test constructs the executor with start_loop=False so the 120 Hz
background thread never runs, then drives one frame at a time with _tick().
OS calls are monkeypatched at module level and recorded into lists.
"""
import math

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
    # Accumulated log2 is ~1.0143 (0.0143 carried over from the 1.01 call);
    # the while loop must emit one notch per full _ZOOM_STEP, not just one
    # notch total — an if-based (single-notch) implementation would also
    # produce a single 120 here and wrongly pass a weaker assertion.
    accumulated = math.log2(1.01) + math.log2(2.0)
    expected_notches = int(accumulated / ae._ZOOM_STEP)
    assert expected_notches == 10
    assert ex.calls["scroll"] == [120] * expected_notches


def test_zoom_out_emits_negative_notches(ex, keys):
    ex.zoom_start()
    ex.zoom_update(0.5)          # log2 = -1.0
    assert ex.calls["scroll"][0] == -120


def test_zoom_update_without_start_still_presses_ctrl(ex, keys):
    ex.zoom_update(1.5)
    assert ("press", "ctrl") in keys


def test_zoom_accumulates_residue_across_subthreshold_updates(ex, keys):
    """Several individually-sub-threshold ratios must still sum to a notch.

    Each call contributes log2(1.01) ~= 0.0144, individually far below
    _ZOOM_STEP (0.10). Six calls (~0.0862) must emit nothing; the residue
    from those six must be carried into the seventh, which crosses the step
    (~0.1005) and fires exactly one notch. This is what proves _zoom_accum
    persists across calls instead of being discarded each time.
    """
    ex.zoom_start()
    for _ in range(6):
        ex.zoom_update(1.01)
    assert ex.calls["scroll"] == []

    ex.zoom_update(1.01)
    assert ex.calls["scroll"] == [120]


def test_zoom_ignores_nonpositive_scale(ex, keys):
    ex.zoom_start()
    ex.zoom_update(0.0)
    ex.zoom_update(-1.0)
    assert ex.calls["scroll"] == []


def test_zoom_ignores_nan_scale(ex, keys):
    """NaN must be rejected like any other non-positive scale.

    scale <= 0.0 is False for NaN, so a naive guard lets it through:
    math.log2(nan) returns nan without raising and poisons _zoom_accum
    (every comparison against NaN is False), permanently silencing the
    notch loops until the next start/end reset.
    """
    ex.zoom_start()
    ex.zoom_update(float("nan"))
    assert ex.calls["scroll"] == []
    assert ex._zoom_accum == 0.0

    # And the accumulator must still work normally afterwards.
    ex.zoom_update(2.0)
    assert ex.calls["scroll"] == [120] * 10


def test_zoom_update_emits_nothing_when_ctrl_press_fails(ex, monkeypatch):
    """If zoom_start() (called internally) fails to hold Ctrl, zoom_update
    must not fall through into emitting plain (non-Ctrl) wheel notches —
    that would silently turn a failed zoom into unwanted page scrolling.
    """
    class BrokenKeyboard:
        @staticmethod
        def press(k):
            raise RuntimeError("boom")

        @staticmethod
        def release(k):
            pass

    monkeypatch.setattr(ae, "keyboard", BrokenKeyboard)

    ex.zoom_update(2.0)
    assert ex.calls["scroll"] == []
    assert ex._zoom_active is False


def test_zoom_end_retries_release_after_a_failed_attempt(ex, monkeypatch):
    """A release() that raises must not be treated as done.

    _zoom_active has to stay True after a failed release so that the
    watchdog (or any later end-of-pinch call) retries — otherwise a single
    transient failure strands Ctrl held forever, which is the exact
    scenario this task exists to prevent.
    """
    events = []
    attempts = {"count": 0}

    class FlakyKeyboard:
        @staticmethod
        def press(k):
            events.append(("press", k))

        @staticmethod
        def release(k):
            attempts["count"] += 1
            if attempts["count"] == 1:
                raise RuntimeError("boom")
            events.append(("release", k))

    monkeypatch.setattr(ae, "keyboard", FlakyKeyboard)

    ex.zoom_start()
    ex.zoom_end()   # release raises: must not be marked released
    assert ex._zoom_active is True
    assert events == [("press", "ctrl")]

    ex.zoom_end()   # retry succeeds
    assert ex._zoom_active is False
    assert events == [("press", "ctrl"), ("release", "ctrl")]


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


def test_zoom_watchdog_throttles_logging_when_release_fails_persistently(
    ex, monkeypatch
):
    """When keyboard.release() fails persistently, the watchdog retries every
    tick (unbounded), but logs only once per stuck episode.

    This prevents the log from being spammed at 120 Hz, which would freeze
    the GUI's Tk log widget.
    """
    # Record log calls
    logs = {"warnings": [], "errors": []}

    class LogRecorder:
        def warning(self, msg, *args):
            logs["warnings"].append((msg, args))

        def error(self, msg, *args):
            logs["errors"].append((msg, args))

        def info(self, msg, *args):
            pass

        def debug(self, msg, *args):
            pass

    # Keyboard that always fails to release
    release_attempts = {"count": 0}

    class AlwaysFailKeyboard:
        @staticmethod
        def press(k):
            pass

        @staticmethod
        def release(k):
            release_attempts["count"] += 1
            raise RuntimeError("release failed")

    # Time control: start at 1000.0, will advance past the timeout
    now = [1000.0]

    monkeypatch.setattr(ex, "_log", LogRecorder())
    monkeypatch.setattr(ae, "keyboard", AlwaysFailKeyboard)
    monkeypatch.setattr(ae.time, "monotonic", lambda: now[0])

    # Start zoom
    ex.zoom_start()
    assert release_attempts["count"] == 0

    # Advance time past idle timeout and tick 50 times
    now[0] += ae._ZOOM_IDLE_TIMEOUT + 0.1
    for _ in range(50):
        ex._tick()

    # The release must have been retried on every tick (unbounded retry)
    assert release_attempts["count"] == 50

    # But the warning/error must have been logged only once each
    assert len(logs["warnings"]) == 1
    assert len(logs["errors"]) == 1
    assert "Zoom idle past" in logs["warnings"][0][0]
    assert "zoom_end() failed" in logs["errors"][0][0]
    assert "release failed" in str(logs["errors"][0][1][0])


def test_zoom_watchdog_re_arms_logging_after_successful_release(
    ex, monkeypatch
):
    """After a stuck episode is logged and resolved, a new stuck episode
    must log again (re-arming, not one-time silence).
    """
    logs = {"warnings": [], "errors": []}

    class LogRecorder:
        def warning(self, msg, *args):
            logs["warnings"].append((msg, args))

        def error(self, msg, *args):
            logs["errors"].append((msg, args))

        def info(self, msg, *args):
            pass

        def debug(self, msg, *args):
            pass

    release_attempts = {"count": 0}
    fail_first_n = {"count": 0}

    class EventuallySucceedsKeyboard:
        @staticmethod
        def press(k):
            pass

        @staticmethod
        def release(k):
            release_attempts["count"] += 1
            fail_first_n["count"] += 1
            # Fail the first 3 attempts, then succeed
            if fail_first_n["count"] <= 3:
                raise RuntimeError("release failed")

    now = [1000.0]

    monkeypatch.setattr(ex, "_log", LogRecorder())
    monkeypatch.setattr(ae, "keyboard", EventuallySucceedsKeyboard)
    monkeypatch.setattr(ae.time, "monotonic", lambda: now[0])

    # First zoom: start and let it get stuck
    ex.zoom_start()
    now[0] += ae._ZOOM_IDLE_TIMEOUT + 0.1

    # Tick until release succeeds (first 3 attempts fail, 4th succeeds)
    for _ in range(5):
        ex._tick()

    # First stuck episode: should have logged warning and error once each
    assert len(logs["warnings"]) == 1
    assert len(logs["errors"]) == 1
    assert release_attempts["count"] == 4  # 3 failures + 1 success

    # Now start a fresh zoom and let it get stuck again
    logs["warnings"].clear()
    logs["errors"].clear()
    fail_first_n["count"] = 0
    release_attempts["count"] = 0

    # Change keyboard to always fail for the second episode
    class AlwaysFailKeyboard2:
        @staticmethod
        def press(k):
            pass

        @staticmethod
        def release(k):
            release_attempts["count"] += 1
            raise RuntimeError("release failed again")

    monkeypatch.setattr(ae, "keyboard", AlwaysFailKeyboard2)

    # Start a fresh zoom (this should re-arm logging)
    ex.zoom_start()
    now[0] += ae._ZOOM_IDLE_TIMEOUT + 0.1

    # Tick a few times
    for _ in range(5):
        ex._tick()

    # Second stuck episode should log again (re-armed)
    assert len(logs["warnings"]) == 1
    assert len(logs["errors"]) == 1
    assert release_attempts["count"] == 5


@pytest.mark.parametrize(
    "method,expected",
    [
        ("app_next", ("alt", "tab")),
        ("app_prev", ("alt", "shift", "tab")),
        ("task_view", ("win", "tab")),
        ("desktop_next", ("ctrl", "win", "right")),
        ("desktop_prev", ("ctrl", "win", "left")),
    ],
)
def test_system_actions_send_the_right_hotkey(ex, monkeypatch, method, expected):
    sent = []
    monkeypatch.setattr(ae.pyautogui, "hotkey", lambda *keys: sent.append(keys))
    getattr(ex, method)()
    assert sent == [expected]


# ── Presentation keys and the laser flag ─────────────────────────────────────

@pytest.fixture
def pressed(monkeypatch):
    sent = []
    monkeypatch.setattr(ae.pyautogui, "press", lambda key: sent.append(("press", key)))
    monkeypatch.setattr(ae.pyautogui, "hotkey", lambda *k: sent.append(("hotkey", *k)))
    return sent


@pytest.mark.parametrize("action,expected", [
    ("next", ("press", "right")),
    ("prev", ("press", "left")),
    ("end", ("press", "esc")),
    ("black", ("press", "b")),
])
def test_present_maps_keys(ex, pressed, action, expected):
    ex.present(action)
    assert pressed == [expected]


@pytest.mark.parametrize("app,expected", [
    ("powerpoint", ("press", "f5")),
    ("slides", ("hotkey", "ctrl", "f5")),   # plain F5 would reload the browser tab
    ("other", ("press", "f5")),
])
def test_start_picks_key_by_foreground_app(ex, pressed, monkeypatch, app, expected):
    monkeypatch.setattr(ae, "foreground_app", lambda: app)
    ex.present("start")
    assert pressed == [expected]


def test_start_falls_back_to_f5_when_detection_raises(ex, pressed, monkeypatch):
    def boom():
        raise OSError("access denied")
    monkeypatch.setattr(ae, "foreground_app", boom)
    ex.present("start")
    assert pressed == [("press", "f5")]


def test_present_unknown_action_presses_nothing(ex, pressed):
    ex.present("rewind")
    assert pressed == []


def test_set_laser_calls_back_only_on_change(ex):
    seen = []
    ex.on_laser_change = seen.append
    ex.set_laser(True)
    ex.set_laser(True)
    ex.set_laser(False)
    assert seen == [True, False]
    assert ex.laser_on is False


def test_set_laser_without_callback_does_not_raise(ex):
    ex.set_laser(True)
    assert ex.laser_on is True
    ex.set_laser(False)


def test_release_all_turns_laser_off(ex):
    seen = []
    ex.on_laser_change = seen.append
    ex.set_laser(True)
    ex.release_all()
    assert seen == [True, False]
    assert ex.laser_on is False


def test_keep_device_state_keeps_keys_and_laser(ex, held):
    # The same phone reconnected while its old, half-open socket was still
    # timing out: that late teardown must not switch the live laser off, nor
    # let go of keys the reconnected phone is holding (its next heartbeat
    # would re-press them).
    seen = []
    ex.on_laser_change = seen.append
    ex.set_laser(True)
    ex.key_down("w")
    ex.release_all(keep_device_state=True)
    assert ex.laser_on is True
    assert seen == [True]
    assert held == [("press", "w")]


# ── Hotkeys and media keys ───────────────────────────────────────────────────

@pytest.fixture
def combos(monkeypatch):
    sent = []
    monkeypatch.setattr(ae.key_input, "combo", lambda names: sent.append(list(names)))
    return sent


def test_hotkey_sends_one_combo(ex, combos):
    ex.hotkey(["ctrl", "c"])
    assert combos == [["ctrl", "c"]]


def test_hotkey_swallows_injection_errors(ex, monkeypatch):
    def boom(names):
        raise OSError("SendInput injected nothing")

    monkeypatch.setattr(ae.key_input, "combo", boom)
    ex.hotkey(["ctrl", "c"])   # must not raise


@pytest.mark.parametrize(
    "method, key",
    [
        ("media_play_pause", "play/pause media"),
        ("media_next", "next track"),
        ("media_prev", "previous track"),
        ("media_stop", "stop media"),
    ],
)
def test_media_actions_press_the_media_key(ex, keys, method, key):
    getattr(ex, method)()
    assert keys == [("tap", key)]


# ── Held keys (gamepad) ──────────────────────────────────────────────────────

@pytest.fixture
def held(monkeypatch):
    """Record key_input presses/releases as ('press'|'release', name)."""
    events = []
    monkeypatch.setattr(ae.key_input, "press", lambda n: events.append(("press", n)))
    monkeypatch.setattr(ae.key_input, "release", lambda n: events.append(("release", n)))
    return events


@pytest.fixture
def now(monkeypatch):
    t = [1000.0]
    monkeypatch.setattr(ae.time, "monotonic", lambda: t[0])
    return t


def test_key_down_presses_once_and_repeats_only_refresh(ex, held, now):
    ex.key_down("space")
    now[0] += 0.5
    ex.key_down("space")
    assert held == [("press", "space")]


def test_key_up_releases_and_forgets(ex, held, now):
    ex.key_down("space")
    ex.key_up("space")
    ex.key_up("space")
    assert held == [("press", "space"), ("release", "space")]


def test_key_up_of_unheld_key_does_nothing(ex, held):
    ex.key_up("space")
    assert held == []


def test_failed_press_is_not_tracked(ex, monkeypatch, now):
    released = []

    def boom(n):
        raise OSError("SendInput injected nothing")

    monkeypatch.setattr(ae.key_input, "press", boom)
    monkeypatch.setattr(ae.key_input, "release", released.append)
    ex.key_down("space")
    ex.key_up("space")
    now[0] += 10
    ex._tick()
    assert released == []


def test_watchdog_releases_after_timeout(ex, held, now):
    start = now[0]
    ex.key_down("up")
    now[0] = start + 1.4
    ex._tick()
    assert ("release", "up") not in held

    now[0] = start + 1.0
    ex.key_down("up")          # heartbeat
    now[0] = start + 2.4
    ex._tick()
    assert ("release", "up") not in held

    now[0] = start + 2.6
    ex._tick()
    assert held == [("press", "up"), ("release", "up")]


def test_failed_key_up_is_retried_on_next_tick(ex, monkeypatch, now):
    attempts = []

    def flaky_release(n):
        attempts.append(n)
        if len(attempts) == 1:
            raise OSError("SendInput injected nothing")

    monkeypatch.setattr(ae.key_input, "press", lambda n: None)
    monkeypatch.setattr(ae.key_input, "release", flaky_release)
    ex.key_down("x")
    ex.key_up("x")              # fails
    ex._tick()                  # retried at once, not after 1.5 s
    assert attempts == ["x", "x"]
    ex._tick()
    assert attempts == ["x", "x"]   # released: no further attempts


def test_key_watchdog_throttles_logging(ex, monkeypatch, now):
    logs = []

    class LogRecorder:
        def warning(self, msg, *args):
            logs.append(msg)

        def error(self, msg, *args):
            logs.append(msg)

        def info(self, msg, *args):
            pass

        def debug(self, msg, *args):
            pass

    attempts = []

    def always_fail(n):
        attempts.append(n)
        raise OSError("nope")

    monkeypatch.setattr(ae.key_input, "press", lambda n: None)
    monkeypatch.setattr(ae.key_input, "release", always_fail)
    monkeypatch.setattr(ex, "_log", LogRecorder())
    ex.key_down("w")
    now[0] += ae._KEY_HOLD_TIMEOUT + 0.1
    for _ in range(100):
        ex._tick()
    assert len(attempts) == 100       # retried every tick
    assert len(logs) <= 1             # but logged once


def test_release_all_releases_held_keys(ex, held):
    ex.key_down("w")
    ex.key_down("space")
    ex.release_all()
    assert sorted(e for e in held if e[0] == "release") == [
        ("release", "space"), ("release", "w")]
    ex._tick()
    assert len(held) == 4
