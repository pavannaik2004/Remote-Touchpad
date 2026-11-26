"""The laser's fading trail, as plain data.

Kept apart from the Qt overlay so tests drive it with an explicit clock,
the same way the phone's gesture recognizer takes injected time. All
coordinates are global logical pixels; ``t`` is seconds on a monotonic clock.

A segment takes its age from its *older* end, so it fades out exactly as
``prune`` drops that sample: nothing pops, nothing lingers.
"""

from __future__ import annotations

import math
from collections import deque
from typing import Optional

TRAIL_SECONDS = 1.5      # a point is gone this long after the cursor passed it
MIN_STEP = 1.0           # px between stored samples
DOT_RADIUS = 20.0        # outer glow radius of the dot
TRAIL_MAX_WIDTH = 10.0   # px, at age 0

Point = tuple[float, float]
Segment = tuple[Point, Point, float, float]   # p0, p1, alpha 0..1, width px

_PAD = DOT_RADIUS + 2.0


class LaserTrail:
    def __init__(self) -> None:
        self._samples: deque[tuple[float, float, float]] = deque()
        self._cursor: Optional[Point] = None
        self._stored_last = False

    @property
    def cursor(self) -> Optional[Point]:
        return self._cursor

    def add(self, t: float, x: float, y: float) -> None:
        """Record where the cursor is now; store it if it has moved enough."""
        if self._samples:
            _, lx, ly = self._samples[-1]
        elif self._cursor is not None:
            lx, ly = self._cursor
        else:
            lx = ly = None
        moved = lx is None or math.hypot(x - lx, y - ly) >= MIN_STEP
        if moved:
            self._samples.append((t, x, y))
        self._stored_last = moved
        self._cursor = (x, y)

    def prune(self, t: float) -> None:
        while self._samples and t - self._samples[0][0] >= TRAIL_SECONDS:
            self._samples.popleft()

    def segments(self, t: float) -> list[Segment]:
        out: list[Segment] = []
        prev = None
        for ts, x, y in self._samples:
            if prev is not None:
                pt, px, py = prev
                alpha = 1.0 - (t - pt) / TRAIL_SECONDS
                if alpha > 0.0:
                    out.append(((px, py), (x, y), min(alpha, 1.0),
                                TRAIL_MAX_WIDTH * min(alpha, 1.0)))
            prev = (ts, x, y)
        return out

    def bounds(self, t: float) -> Optional[tuple[float, float, float, float]]:
        """(x, y, w, h) around the live trail and the dot, glow included."""
        if self._cursor is None:
            return None
        xs = [self._cursor[0]] + [x for _, x, _ in self._samples]
        ys = [self._cursor[1]] + [y for _, _, y in self._samples]
        x0, y0 = min(xs) - _PAD, min(ys) - _PAD
        return (x0, y0, max(xs) + _PAD - x0, max(ys) + _PAD - y0)

    def idle(self, t: float) -> bool:
        """Nothing left to fade and the cursor hasn't moved: skip painting."""
        return len(self._samples) < 2 and not self._stored_last

    def clear(self) -> None:
        self._samples.clear()
        self._cursor = None
        self._stored_last = False
