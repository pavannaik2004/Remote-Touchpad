# ─────────────────────────────────────────────────────────────────
# server/session.py  –  one connected phone
# ─────────────────────────────────────────────────────────────────
"""
A Session wraps one WebSocket connection and gives the rest of the server
a way to talk back to the phone.

``send()`` and ``close()`` are safe to call from ANY thread (the asyncio
server thread, the Tk main thread, a clipboard watcher...). Both hop onto
the server's event loop with ``call_soon_threadsafe``; the actual I/O runs
as a task there. A peer that has already gone away is not an error.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any, Optional

from websockets.exceptions import ConnectionClosed

from utils.logger import get_logger

_log = get_logger("Session")


class Session:
    def __init__(self, ws: Any, loop: asyncio.AbstractEventLoop,
                 remote_addr: tuple) -> None:
        self._ws = ws
        self._loop = loop
        self.remote_addr = remote_addr
        self.ip: str = str(remote_addr[0]) if remote_addr else ""
        self.device_id: Optional[str] = None
        self.device_name: Optional[str] = None
        self.authenticated: bool = False

    def send(self, msg: dict) -> None:
        text = json.dumps(msg)
        self._schedule(self._safe_send(text))

    def close(self, code: int = 1000, reason: str = "") -> None:
        self._schedule(self._safe_close(code, reason))

    # ── internals ────────────────────────────────────────────────────────────

    def _schedule(self, coro) -> None:
        try:
            self._loop.call_soon_threadsafe(asyncio.ensure_future, coro)
        except RuntimeError:
            # Loop already closed — the connection is gone anyway.
            coro.close()

    async def _safe_send(self, text: str) -> None:
        try:
            await self._ws.send(text)
        except ConnectionClosed:
            pass
        except Exception as exc:
            _log.error("send to %s failed: %s", self.ip, exc)

    async def _safe_close(self, code: int, reason: str) -> None:
        try:
            await self._ws.close(code, reason)
        except Exception as exc:
            _log.debug("close of %s raised: %s", self.ip, exc)
