"""LaserOverlay: one click-through window per screen, painted from LaserTrail.

Runs offscreen. A fake clock and a fake cursor drive _tick() one frame at a
time, the same way the executor's tests drive _tick().
"""
import pytest
from PySide6.QtCore import QPoint, Qt
from PySide6.QtGui import QGuiApplication

from gui.laser_overlay import LaserOverlay


class Clock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t


@pytest.fixture
def rig(qtbot):
    clock = Clock()
    pos = [QPoint(100, 100)]
    lo = LaserOverlay(clock=clock, cursor=lambda: pos[0])
    lo.clock, lo.pos = clock, pos
    yield lo
    lo.dispose()


def record_updates(lo):
    calls = []
    for ov in lo.overlays:
        ov.update = lambda *a, _ov=ov: calls.append((_ov, a[0] if a else None))
    return calls


def step(lo, dt=0.016, to=None):
    lo.clock.t += dt
    if to is not None:
        lo.pos[0] = QPoint(*to)
    lo._tick()


def test_set_on_shows_one_overlay_per_screen_and_starts_timer(rig):
    rig.set_on(True)
    assert len(rig.overlays) == len(QGuiApplication.screens())
    assert all(ov.isVisible() for ov in rig.overlays)
    assert rig.is_on and rig._timer.isActive()
    for ov in rig.overlays:
        assert ov.geometry() == ov.screen().geometry()


def test_set_off_hides_stops_timer_and_clears_trail(rig):
    rig.set_on(True)
    step(rig, to=(300, 100))
    rig.set_on(False)
    assert not rig.is_on and not rig._timer.isActive()
    assert not any(ov.isVisible() for ov in rig.overlays)
    assert rig._trail.cursor is None


def test_overlay_flags_are_click_through(rig):
    for ov in rig.overlays:
        flags = ov.windowFlags()
        for f in (Qt.WindowTransparentForInput, Qt.WindowStaysOnTopHint, Qt.Tool,
                  Qt.WindowDoesNotAcceptFocus, Qt.FramelessWindowHint):
            assert flags & f, f
        assert ov.testAttribute(Qt.WA_TransparentForMouseEvents)
        assert ov.testAttribute(Qt.WA_TranslucentBackground)
        assert ov.testAttribute(Qt.WA_ShowWithoutActivating)


def test_moving_cursor_repaints_dirty_rect_only(rig):
    rig.set_on(True)
    step(rig)
    calls = record_updates(rig)
    step(rig, to=(200, 150))
    assert len(calls) == 1
    ov, rect = calls[0]
    assert rect.width() < ov.width() and rect.height() < ov.height()
    assert rect.contains(QPoint(200, 150)) and rect.contains(QPoint(100, 100))


def test_idle_ticks_do_not_repaint(rig):
    rig.set_on(True)
    step(rig)
    step(rig, to=(300, 100))
    step(rig, dt=2.0)            # trail fully faded, cursor parked
    step(rig)
    calls = record_updates(rig)
    for _ in range(10):
        step(rig)
    assert calls == []


def test_tail_is_erased_when_trail_goes_idle(rig):
    rig.set_on(True)
    step(rig)
    step(rig, to=(300, 100))
    calls = record_updates(rig)
    step(rig, dt=2.0)            # the tick on which the trail goes idle
    assert len(calls) == 1
    _, rect = calls[0]
    assert rect.contains(QPoint(100, 100)) and rect.contains(QPoint(300, 100))


def test_tick_reasserts_topmost_every_60_ticks(rig):
    rig.set_on(True)
    counts = {}
    for ov in rig.overlays:
        counts[id(ov)] = 0
        ov.raise_topmost = lambda _k=id(ov): counts.__setitem__(_k, counts[_k] + 1)
    for _ in range(120):
        step(rig)                # a parked cursor: idle, but still re-raised
    assert set(counts.values()) == {2}


def test_screen_removed_drops_overlay(rig):
    rig.set_on(True)
    screen = rig.overlays[0].screen()
    before = len(rig.overlays)
    rig._on_screen_removed(screen)
    assert len(rig.overlays) == before - 1
    step(rig, to=(150, 120))     # must not touch the dropped overlay
    rig._on_screen_added(screen)
    assert len(rig.overlays) == before
    assert all(ov.isVisible() for ov in rig.overlays)


def test_paint_draws_dot_and_fading_trail(rig):
    rig.set_on(True)
    step(rig)                       # (100, 100)
    step(rig, dt=0.5 / 3, to=(300, 100))
    img = rig.overlays[0].grab().toImage()
    dot = img.pixelColor(300, 100)
    assert dot.red() > 200 and dot.alpha() > 200 and dot.green() < 80
    mid = img.pixelColor(200, 100)  # on the trail, a third faded
    assert mid.red() > 200 and 0 < mid.alpha() < dot.alpha()
    assert img.pixelColor(200, 300).alpha() == 0   # off the trail: clear
    step(rig, dt=2.0)               # fully faded
    img = rig.overlays[0].grab().toImage()
    assert img.pixelColor(200, 100).alpha() == 0


def test_dispose_destroys_overlays_on_the_gui_thread(rig):
    # Shown top-level windows left to the garbage collector get destroyed on
    # whatever thread it runs in, which Qt forbids; dispose() tears them down
    # here, deterministically.
    import shiboken6
    from PySide6.QtCore import QCoreApplication, QEvent
    rig.set_on(True)
    ovs = rig.overlays
    rig.dispose()
    assert rig.overlays == [] and not rig.is_on and not rig._timer.isActive()
    QCoreApplication.sendPostedEvents(None, QEvent.DeferredDelete)
    assert not any(shiboken6.isValid(ov) for ov in ovs)
    rig.dispose()                    # idempotent
