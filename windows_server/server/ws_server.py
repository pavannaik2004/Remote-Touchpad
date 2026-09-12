# ─────────────────────────────────────────────────────────────────
# server/ws_server.py  –  asyncio WebSocket server
# ─────────────────────────────────────────────────────────────────
"""
WebSocketServer – replaces the old TCP ConnectionManager.

Architecture
------------
* Uses asyncio + websockets for a non-blocking event loop.
* Handles one-at-a-time persistent WebSocket connections from the
  Flutter app (though multiple simultaneous connections are safe).
* Parses every incoming frame as UTF-8 JSON and dispatches to
  CommandParser.  All command parsing is synchronous and sub-µs;
  clicking or typing calls pyautogui which is fast enough not to
  block the event loop meaningfully on LAN frame rates.
* Exposes a thread-safe WebSocketServerThread wrapper so gui/app.py
  can call the familiar .start() / .stop() API without asyncio
  knowledge.

JSON frame format (Flutter → Server)
--------------------------------------
  {"type":"move",         "dx":<float>,  "dy":<float>}
  {"type":"click",        "button":"left"|"right"|"double"}
  {"type":"scroll",       "dx":<float>,  "dy":<float>}
  {"type":"scroll_fling", "vx":<float>,  "vy":<float>}
  {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<float>}
  {"type":"key",          "text":<str>}
  {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
                                  "volume_up"|"volume_down"|"mute"|
                                  "app_prev"|"app_next"|"task_view"|
                                  "desktop_prev"|"desktop_next"}
  {"type":"drag",         "state":"start"|"end"}

Performance notes
-----------------
* compression=None  – disables per_message_deflate; saves ~1–2 ms CPU
  per frame and removes unpredictable deflate latency.
* ping_interval=20  – keeps NAT entries alive; pong timeout=30 s.
* move packets arrive at ~120 Hz (~40 bytes each); the event loop
  handles them in <<1 ms each, which is well within one frame budget.
"""

from __future__ import annotations

import asyncio
import json
from typing import Optional

import websockets

import config
from server.command_parser import CommandParser
from utils.logger import get_logger


# ── Core asyncio server ───────────────────────────────────────────────────────

class WebSocketServer:
    """
    Pure asyncio WebSocket server.  Run via ``await server.start()``.
    """

    def __init__(
        self,
        parser: CommandParser,
        host: str = config.HOST,
        port: int = config.PORT,
    ) -> None:
        self._parser = parser
        self._host = host
        self._port = port
        self._log = get_logger(self.__class__.__name__)
        self._stop_event: Optional[asyncio.Event] = None

    async def start(self) -> None:
        """
        Start the WebSocket listener.  Suspends until ``request_stop()``
        is called from the same or another coroutine / thread-safe call.
        """
        self._stop_event = asyncio.Event()

        self._log.info(
            "WebSocket server starting on ws://%s:%d", self._host, self._port
        )

        async with websockets.serve(
            self._handle_connection,
            self._host,
            self._port,
            ping_interval=20,
            ping_timeout=30,
            max_size=65_536,       # 64 KB per frame – more than enough for JSON
            compression=None,      # no deflate – lower latency, less CPU
        ):
            self._log.info(
                "WebSocket server ready — waiting for connections on port %d",
                self._port,
            )
            await self._stop_event.wait()   # block until stop_event is set

        self._log.info("WebSocket server shut down cleanly.")

    def request_stop(self) -> None:
        """
        Signal the running server to stop.  Safe to call from any thread.
        The caller (WebSocketServerThread) must have stored a reference to the
        event loop in ``self._loop`` before calling this.
        """
        if self._stop_event is not None and self._loop is not None:
            self._loop.call_soon_threadsafe(self._stop_event.set)

    # Stored by WebSocketServerThread so request_stop() can reach it
    _loop: Optional[asyncio.AbstractEventLoop] = None

    # ── Connection handler ────────────────────────────────────────────────────

    async def _handle_connection(self, ws) -> None:   # type: ignore[no-untyped-def]
        """
        Async generator that reads all frames from one connected client.
        Runs as an independent coroutine for each connection.
        """
        addr = ws.remote_address
        self._log.info("Client connected: %s:%s", *addr)

        try:
            async for raw in ws:
                # Decode bytes frames to str
                if isinstance(raw, bytes):
                    raw = raw.decode("utf-8", errors="ignore")

                # Fast JSON parse
                try:
                    packet = json.loads(raw)
                except json.JSONDecodeError:
                    self._log.warning(
                        "Invalid JSON from %s — ignored: %.80r", addr, raw
                    )
                    continue

                if not isinstance(packet, dict):
                    self._log.warning(
                        "Non-object JSON from %s — ignored", addr
                    )
                    continue

                # Dispatch – synchronous, fast, never blocks the event loop
                # for meaningful time (move just accumulates; click is <1 ms)
                self._parser.parse_and_execute(packet)

        except websockets.exceptions.ConnectionClosedOK:
            pass  # clean disconnect
        except websockets.exceptions.ConnectionClosedError as exc:
            self._log.warning(
                "Connection closed with error from %s: %s", addr, exc
            )
        except Exception as exc:
            self._log.error(
                "Unexpected error in handler for %s: %s", addr, exc
            )
        finally:
            # A client can vanish mid-drag or mid-pinch; release anything held.
            self._parser.on_client_disconnected()
            self._log.info("Client disconnected: %s:%s", *addr)


# ── Thread wrapper (drop-in replacement for ConnectionManager) ────────────────

class WebSocketServerThread:
    """
    Runs WebSocketServer inside a dedicated asyncio event loop
    on a daemon background thread.

    API is intentionally identical to the old ``ConnectionManager``:
      thread = WebSocketServerThread(parser, host=..., port=...)
      thread.start()   # called from a daemon thread – blocks until stopped
      thread.stop()    # called from GUI thread – signals the loop to stop
    """

    def __init__(
        self,
        parser: CommandParser,
        host: str = config.HOST,
        port: int = config.PORT,
    ) -> None:
        self._ws_server = WebSocketServer(parser, host=host, port=port)
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        self._log = get_logger(self.__class__.__name__)

    # ── Lifecycle ─────────────────────────────────────────────────────────────

    def start(self) -> None:
        """
        Create a fresh event loop, wire it into the WS server, and block
        until stop() is called.  Intended to run on a daemon thread.
        """
        self._loop = asyncio.new_event_loop()
        # Share the loop reference so request_stop() can schedule onto it
        self._ws_server._loop = self._loop
        asyncio.set_event_loop(self._loop)
        try:
            self._loop.run_until_complete(self._ws_server.start())
        except RuntimeError as exc:
            # loop.stop() raises RuntimeError("Event loop stopped before
            # Future completed") – that is our expected shutdown path.
            self._log.debug("Event loop exited: %s", exc)
        except Exception as exc:
            self._log.error("Server error: %s", exc)
            raise
        finally:
            # websockets.serve() context manager already closed all connections.
            # Just close the loop cleanly.
            try:
                self._loop.close()
            except Exception:
                pass
            self._loop = None

    def stop(self) -> None:
        """Thread-safe: signals the asyncio event loop to stop."""
        if self._loop and not self._loop.is_closed():
            self._ws_server.request_stop()
        self._log.info("Server stopped.")
