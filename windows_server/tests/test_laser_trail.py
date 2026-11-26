"""LaserTrail: the fading trail's state, driven by an explicit clock."""
import pytest

from gui.laser_trail import TRAIL_SECONDS, LaserTrail


def test_trail_lasts_one_and_a_half_seconds():
    assert TRAIL_SECONDS == 1.5


def test_still_cursor_stores_nothing():
    tr = LaserTrail()
    tr.add(0.0, 100.0, 100.0)
    tr.add(0.5, 100.4, 100.0)       # under MIN_STEP from the previous cursor
    assert tr.segments(0.5) == []
    assert tr.cursor == (100.4, 100.0)


def test_slow_drift_is_not_swallowed():
    # Each tick moves under MIN_STEP, but the distance is measured from the
    # last *stored* sample, so a slow, deliberate drift still draws a trail.
    tr = LaserTrail()
    for i in range(5):
        tr.add(i * 0.016, 100.0 + i * 0.5, 100.0)
    assert len(tr.segments(0.1)) == 2      # stored at x=100, 101, 102


def test_still_cursor_after_fade_is_not_restored():
    # Once everything has faded, a parked cursor must not be re-stored every
    # tick, or the overlay would never go idle.
    tr = LaserTrail()
    tr.add(0.0, 10.0, 10.0)
    tr.prune(2.0)
    tr.add(2.0, 10.0, 10.0)
    tr.add(2.016, 10.0, 10.0)
    assert tr.idle(2.016) is True


def test_alpha_and_width_fall_linearly():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    tr.add(0.75, 100.0, 0.0)
    (seg,) = tr.segments(0.75)
    p0, p1, alpha, width = seg
    assert (p0, p1) == ((0.0, 0.0), (100.0, 0.0))
    assert alpha == pytest.approx(0.5)      # age of the older end: 0.75 / 1.5
    assert width == pytest.approx(5.0)      # TRAIL_MAX_WIDTH * alpha


def test_segment_gone_at_1_5_s():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    tr.add(0.75, 100.0, 0.0)
    tr.prune(1.5)
    assert tr.segments(1.5) == []


def test_bounds_covers_trail_and_glow():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    tr.add(0.1, 100.0, 50.0)
    assert tr.bounds(0.1) == (-22.0, -22.0, 144.0, 94.0)


def test_bounds_none_before_any_cursor():
    assert LaserTrail().bounds(0.0) is None


def test_idle_after_fade_with_still_cursor():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    tr.add(0.1, 100.0, 0.0)
    tr.add(1.0, 100.0, 0.0)          # stopped
    assert tr.idle(1.0) is False     # the trail is still fading
    tr.add(1.6, 100.0, 0.0)
    tr.prune(1.6)
    assert tr.idle(1.6) is True


def test_moving_cursor_is_not_idle():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    assert tr.idle(0.0) is False     # the first sample is a move onto the screen


def test_clear_empties_everything():
    tr = LaserTrail()
    tr.add(0.0, 0.0, 0.0)
    tr.add(0.1, 50.0, 0.0)
    tr.clear()
    assert tr.segments(0.1) == []
    assert tr.cursor is None
