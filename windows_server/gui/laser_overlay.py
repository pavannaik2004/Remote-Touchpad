"""The Presentation tab's laser pointer: a red dot with a fading trail.

One frameless, translucent, click-through, always-on-top window covers each
screen. One per screen, not one spanning the desktop: a single window
across screens at different scales is the case Windows and Qt place badly.
Each window lives on its own screen at that screen's scale.

``LaserOverlay`` owns the trail, the 60 Hz timer and the per-screen windows.
The timer runs only while the laser is on. Each tick repaints only the
rectangle the dot and trail covered last tick and cover now (the old one
erases the tail). Once the trail has faded and the cursor is parked, ticks
stop painting entirely.

The system cursor is never hidden, because a crash would leave it invisible
system-wide. The dot sits centred on the hotspot instead.

Fed only by ``ServerController.laser_changed``. Never imports ``server.*``.
"""

from __future__ import annotations

import ctypes
import time
from ctypes import wintypes
from typing import Callable, Optional

from PySide6.QtCore import QObject, QPoint, QPointF, QRect, QRectF, Qt, QTimer
from PySide6.QtGui import QColor, QCursor, QGuiApplication, QPainter, QPen, QScreen
from PySide6.QtWidgets import QWidget

from gui.laser_trail import DOT_RADIUS, LaserTrail

_RED = (255, 40, 40)
# (radius, alpha) from the outer glow inwards; the last is the solid core.
_DOT_RINGS = ((DOT_RADIUS, 40), (14.0, 70), (9.0, 130), (5.0, 255))
_TRAIL_ALPHA = 200   # alpha of a brand-new trail segment

# ── Win32 belt and braces for click-through ───────────────────────────────────
_GWL_EXSTYLE = -20
_WS_EX_TRANSPARENT = 0x00000020
_WS_EX_TOOLWINDOW = 0x00000080
_WS_EX_LAYERED = 0x00080000
_WS_EX_NOACTIVATE = 0x08000000
_HWND_TOPMOST = -1
_SWP_NOSIZE, _SWP_NOMOVE, _SWP_NOACTIVATE = 0x0001, 0x0002, 0x0010

_user32 = None


def _win32():
    """A private user32 handle, so argtypes set here don't leak elsewhere."""
    global _user32
    if _user32 is None:
        u = ctypes.WinDLL("user32", use_last_error=True)
        u.GetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int]
        u.GetWindowLongPtrW.restype = ctypes.c_ssize_t
        u.SetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_ssize_t]
        u.SetWindowLongPtrW.restype = ctypes.c_ssize_t
        u.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int,
                                   ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
        u.SetWindowPos.restype = wintypes.BOOL
        _user32 = u
    return _user32


def _native() -> bool:
    return QGuiApplication.platformName() == "windows"


class _ScreenOverlay(QWidget):
    """A transparent window exactly covering one screen."""

    def __init__(self, screen: QScreen, trail: LaserTrail,
                 clock: Callable[[], float]) -> None:
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
                         | Qt.Tool | Qt.WindowTransparentForInput
                         | Qt.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WA_TranslucentBackground)
        self.setAttribute(Qt.WA_ShowWithoutActivating)
        self.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.setAttribute(Qt.WA_NoSystemBackground)
        self._trail, self._clock = trail, clock
        self._styled = False
        self.setScreen(screen)
        self.setGeometry(screen.geometry())
        screen.geometryChanged.connect(self.setGeometry)

    def showEvent(self, event) -> None:
        super().showEvent(event)
        if _native() and not self._styled:
            self._styled = True
            try:
                u, hwnd = _win32(), int(self.winId())
                style = u.GetWindowLongPtrW(hwnd, _GWL_EXSTYLE)
                u.SetWindowLongPtrW(hwnd, _GWL_EXSTYLE, style | _WS_EX_LAYERED
                                    | _WS_EX_TRANSPARENT | _WS_EX_NOACTIVATE
                                    | _WS_EX_TOOLWINDOW)
            except Exception:
                pass   # Qt's own flags already make it click-through
        self.raise_topmost()

    def raise_topmost(self) -> None:
        """Get back above a slideshow window opened after ours."""
        if not _native() or not self.isVisible():
            return
        try:
            _win32().SetWindowPos(int(self.winId()), _HWND_TOPMOST, 0, 0, 0, 0,
                                  _SWP_NOMOVE | _SWP_NOSIZE | _SWP_NOACTIVATE)
        except Exception:
            pass

    def paintEvent(self, event) -> None:
        t = self._clock()
        cursor = self._trail.cursor
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        p.setClipRect(event.rect())
        p.setCompositionMode(QPainter.CompositionMode_Source)
        p.fillRect(event.rect(), Qt.transparent)
        p.setCompositionMode(QPainter.CompositionMode_SourceOver)
        for (x0, y0), (x1, y1), alpha, width in self._trail.segments(t):
            pen = QPen(QColor(*_RED, int(_TRAIL_ALPHA * alpha)), width)
            pen.setCapStyle(Qt.RoundCap)
            p.setPen(pen)
            p.drawLine(self.mapFromGlobal(QPointF(x0, y0)),
                       self.mapFromGlobal(QPointF(x1, y1)))
        if cursor is not None:
            c = self.mapFromGlobal(QPointF(*cursor))
            p.setPen(Qt.NoPen)
            for radius, alpha in _DOT_RINGS:
                p.setBrush(QColor(*_RED, alpha))
                p.drawEllipse(c, radius, radius)
        p.end()


class LaserOverlay(QObject):
    TICK_MS = 16
    TOPMOST_EVERY = 60   # ticks, about once a second

    def __init__(self, clock: Callable[[], float] = time.monotonic,
                 cursor: Callable[[], QPoint] = QCursor.pos,
                 parent: Optional[QObject] = None) -> None:
        super().__init__(parent)
        self._clock, self._cursor = clock, cursor
        self._trail = LaserTrail()
        self._overlays: dict[QScreen, _ScreenOverlay] = {}
        self._on = False
        self._ticks = 0
        self._last_bounds: Optional[QRectF] = None
        self._was_idle = False
        self._disposed = False

        self._timer = QTimer(self)
        self._timer.setInterval(self.TICK_MS)
        self._timer.setTimerType(Qt.PreciseTimer)
        self._timer.timeout.connect(self._tick)

        app = QGuiApplication.instance()
        for screen in app.screens():
            self._on_screen_added(screen)
        app.screenAdded.connect(self._on_screen_added)
        app.screenRemoved.connect(self._on_screen_removed)

    @property
    def is_on(self) -> bool:
        return self._on

    @property
    def overlays(self) -> list[_ScreenOverlay]:
        return list(self._overlays.values())

    def set_on(self, on: bool) -> None:
        if on == self._on:
            return
        self._on = on
        self._ticks = 0
        self._last_bounds = None
        self._was_idle = False
        self._trail.clear()
        if on:
            for ov in self._overlays.values():
                ov.show()
            self._timer.start()
        else:
            self._timer.stop()
            for ov in self._overlays.values():
                ov.hide()

    def dispose(self) -> None:
        """Turn off and destroy every overlay window, here on the GUI thread.

        The windows are parentless top-levels. Left to the garbage collector,
        they would be destroyed on whichever thread it happens to run in
        (a server or socket thread), which Qt does not allow.
        """
        self.set_on(False)
        if self._disposed:
            return
        self._disposed = True
        app = QGuiApplication.instance()
        if app is not None:
            try:
                app.screenAdded.disconnect(self._on_screen_added)
                app.screenRemoved.disconnect(self._on_screen_removed)
            except (RuntimeError, TypeError):
                pass
        for screen in list(self._overlays):
            self._on_screen_removed(screen)

    # ── Screens coming and going (a projector plugged in mid-talk) ───────────

    def _on_screen_added(self, screen: QScreen) -> None:
        if screen in self._overlays:
            return
        ov = _ScreenOverlay(screen, self._trail, self._clock)
        self._overlays[screen] = ov
        if self._on:
            ov.show()

    def _on_screen_removed(self, screen: QScreen) -> None:
        ov = self._overlays.pop(screen, None)
        if ov is not None:
            ov.close()
            ov.deleteLater()

    # ── The frame ────────────────────────────────────────────────────────────

    def _tick(self) -> None:
        self._ticks += 1
        if self._ticks % self.TOPMOST_EVERY == 0:
            for ov in self._overlays.values():
                ov.raise_topmost()

        t = self._clock()
        pos = self._cursor()
        self._trail.add(t, float(pos.x()), float(pos.y()))
        self._trail.prune(t)
        idle = self._trail.idle(t)
        if idle and self._was_idle:
            return   # nothing has changed since the last paint

        b = self._trail.bounds(t)
        now = QRectF(*b) if b is not None else None
        dirty = now if self._last_bounds is None else (
            self._last_bounds if now is None else self._last_bounds.united(now))
        self._last_bounds, self._was_idle = now, idle
        if dirty is None:
            return

        area = dirty.toAlignedRect()
        for ov in self._overlays.values():
            g = ov.geometry()
            if g.intersects(area):
                local = area.translated(-g.topLeft())
                ov.update(local.intersected(QRect(QPoint(0, 0), g.size())))
