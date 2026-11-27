# ─────────────────────────────────────────────────────────────────
# server/ws_server.py  –  asyncio WebSocket server
# ─────────────────────────────────────────────────────────────────
"""
WebSocketServer – replaces the old TCP ConnectionManager.

Architecture
------------
* Uses asyncio + websockets for a non-blocking event loop.
* Every connection must authenticate before any input is executed: the
  server sends a ``challenge``, the first client frame must be ``pair``
  (PIN) or ``hello`` (HMAC proof from a saved token). See server/auth.py.
* After auth, every incoming frame is parsed as UTF-8 JSON and dispatched
  to CommandParser.  All command parsing is synchronous and sub-µs;
  clicking or typing calls pyautogui which is fast enough not to
  block the event loop meaningfully on LAN frame rates.
* Each connection gets a ``Session`` (server/session.py) whose ``send()``
  lets any thread push a frame back to that phone.
* Exposes a thread-safe WebSocketServerThread wrapper so gui/controller.py
  can call the familiar .start() / .stop() API without asyncio
  knowledge.

Handshake (both directions)
---------------------------
  S→C {"type":"challenge", "nonce":<hex32>, "server_name":<str>, "proto":2}
  C→S {"type":"pair",  "device_id":<str>, "device_name":<str>, "pin":"123456"}
   or {"type":"hello", "device_id":<str>, "device_name":<str>,
       "proof":<hex>}          // HMAC-SHA256(key=token, msg=nonce)
  S→C {"type":"auth_ok", "token":<hex64>}   // token only after "pair"
   or {"type":"auth_fail", "reason":"unknown_device"|"bad_pin"|"locked"|
                                    "bad_request"}  → close code 4401
  No first frame within HANDSHAKE_TIMEOUT → close code 4408.

JSON frame format after auth (Flutter → Server)
-----------------------------------------------
  {"type":"move",         "dx":<float>,  "dy":<float>}
  {"type":"click",        "button":"left"|"right"|"double"}
  {"type":"scroll",       "dx":<float>,  "dy":<float>}
  {"type":"scroll_fling", "vx":<float>,  "vy":<float>}
  {"type":"zoom",         "phase":"start"|"update"|"end", "scale":<float>}
  {"type":"key",          "text":<str>}
  {"type":"action",       "name":"alt_tab"|"win_d"|"enter"|"backspace"|
                                  "volume_up"|"volume_down"|"mute"|
                                  "app_prev"|"app_next"|"task_view"|
                                  "desktop_prev"|"desktop_next"|
                                  "media_play_pause"|"media_next"|
                                  "media_prev"|"media_stop"}
  {"type":"drag",         "state":"start"|"end"}
  {"type":"present",      "action":"next"|"prev"|"start"|"end"|"black"}
  {"type":"laser",        "on":<bool>}
  {"type":"hotkey",       "keys":[<str>, ...]}  // 1–4 distinct names from
                                     // server/keys.py:KEYS; pressed in
                                     // order, released in reverse
  {"type":"key_down",     "key":<str>}   // hold a KEYS name; the phone repeats
  {"type":"key_up",       "key":<str>}   // it every 0.5 s while held, and the
                                         // PC releases a key not refreshed
                                         // for 1.5 s
  {"type":"clipboard_set",   "text":<str>}   // phone text → PC clipboard
  {"type":"clipboard_get"}                   // ask for the PC clipboard
  {"type":"clipboard_watch", "on":<bool>}    // push PC changes to this socket
  {"type":"file_start",  "id":<str>, "name":<str>, "size":<int>}
  {"type":"file_chunk",  "id":<str>, "seq":<int>, "data":<base64>}
  {"type":"file_end",    "id":<str>}
  {"type":"file_cancel", "id":<str>}
     // Send file tab: ≤ 32 KB raw per chunk, ≤ 4 unacked, 2 GiB max.

Server → phone after auth (via Session.send)
--------------------------------------------
  {"type":"clipboard", "text":<str>, "truncated":<bool>}
     // server/clipboard.py: answers clipboard_get ("" = no text on the PC)
     // and is pushed to watching sessions on each PC copy. Cut to 64 KB.
  {"type":"file_ack",   "id":<str>, "seq":<int>}     // chunk written
  {"type":"file_saved", "id":<str>, "name":<str>, "path":<str>}
  {"type":"file_error", "id":<str>, "reason":<str>}
     // server/file_receiver.py; reasons are listed there.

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
import socket
from typing import Any, Callable, Optional

import websockets
from websockets.exceptions import ConnectionClosedError, ConnectionClosedOK

import config
import server.auth as auth_mod
from server.auth import Authenticator
from server.command_parser import CommandParser
from server.session import Session
from utils.logger import get_logger

CLOSE_AUTH_FAILED = 4401
CLOSE_AUTH_TIMEOUT = 4408


# ── Core asyncio server ───────────────────────────────────────────────────────

class WebSocketServer:
    """
    Pure asyncio WebSocket server.  Run via ``await server.start()``.
    """

    def __init__(
        self,
        parser: CommandParser,
        auth: Authenticator,
        host: str = config.HOST,
        port: int = config.PORT,
        server_name: Optional[str] = None,
        on_ready: Optional[Callable[[int], None]] = None,
        on_sessions_changed: Optional[Callable[[], None]] = None,
    ) -> None:
        self._parser = parser
        self._on_ready = on_ready
        self._on_sessions_changed = on_sessions_changed
        # Immutable snapshot, replaced (never mutated) on the loop thread so
        # other threads can read it without a lock.
        self._connected_ids: frozenset[str] = frozenset()
        self._auth = auth
        self._host = host
        self._port = port
        self._server_name = server_name or socket.gethostname()
        self._log = get_logger(self.__class__.__name__)
        self._stop_event: Optional[asyncio.Event] = None
        self._server: Any = None
        self.sessions: set[Session] = set()

    async def start(self) -> None:
        """
        Start the WebSocket listener.  Suspends until ``request_stop()``
        is called from the same or another coroutine / thread-safe call.
        """
        self._stop_event = asyncio.Event()
        self._loop = asyncio.get_running_loop()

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
        ) as server:
            self._server = server
            bound = server.sockets[0].getsockname()[1] if server.sockets else self._port
            self._log.info(
                "WebSocket server ready — waiting for connections on port %d",
                bound,
            )
            self._notify(self._on_ready, bound)
            await self._stop_event.wait()   # block until stop_event is set

        self._server = None
        self._log.info("WebSocket server shut down cleanly.")

    def request_stop(self) -> None:
        """
        Signal the running server to stop.  Safe to call from any thread.
        """
        if self._stop_event is not None and self._loop is not None:
            self._loop.call_soon_threadsafe(self._stop_event.set)

    def disconnect_all(self) -> None:
        """Close every connected session. Must run on the server's loop
        thread; use WebSocketServerThread.disconnect_all() from elsewhere."""
        for session in list(self.sessions):
            session.close()

    def disconnect_device(self, device_id: str) -> None:
        """Close every session of one device. Loop thread only."""
        for session in list(self.sessions):
            if session.device_id == device_id:
                session.close()

    def connected_device_ids(self) -> set[str]:
        """Snapshot of authenticated device ids. Safe from any thread."""
        return set(self._connected_ids)

    def _sessions_updated(self) -> None:
        self._connected_ids = frozenset(
            s.device_id for s in self.sessions if s.device_id
        )
        self._notify(self._on_sessions_changed)

    def _notify(self, fn: Optional[Callable[..., None]], *args) -> None:
        """Observer callbacks must never be able to break the server."""
        if fn is None:
            return
        try:
            fn(*args)
        except Exception as exc:
            self._log.error("callback %r failed: %s", fn, exc)

    # Set by start(); also pre-set by WebSocketServerThread.
    _loop: Optional[asyncio.AbstractEventLoop] = None

    # ── Connection handler ────────────────────────────────────────────────────

    async def _authenticate(self, ws, session: Session) -> bool:
        """Run the challenge/response handshake. Returns True on success;
        on failure the connection has already been told why and closed."""
        nonce = self._auth.new_nonce()
        await ws.send(json.dumps({
            "type": "challenge", "nonce": nonce,
            "server_name": self._server_name, "proto": 2,
        }))

        try:
            raw = await asyncio.wait_for(ws.recv(), auth_mod.HANDSHAKE_TIMEOUT)
        except asyncio.TimeoutError:
            self._log.warning("Auth timeout from %s", session.ip)
            await ws.close(CLOSE_AUTH_TIMEOUT, "auth timeout")
            return False

        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", errors="ignore")
        try:
            packet = json.loads(raw)
        except (json.JSONDecodeError, TypeError):
            packet = None

        result = self._auth.handle(packet, nonce, session.ip)
        await ws.send(json.dumps(result.reply))
        if not result.ok:
            reason = result.reply.get("reason", "")
            self._log.warning("Auth failed from %s: %s", session.ip, reason)
            await ws.close(CLOSE_AUTH_FAILED, reason)
            return False

        session.device_id = result.device_id
        session.device_name = result.device_name
        session.authenticated = True
        return True

    async def _handle_connection(self, ws) -> None:   # type: ignore[no-untyped-def]
        """
        Authenticates one connected client, then reads all of its frames.
        Runs as an independent coroutine for each connection.
        """
        addr = ws.remote_address
        session = Session(ws, asyncio.get_running_loop(), addr)
        self._log.info("Client connected: %s:%s", addr[0], addr[1])

        try:
            if not await self._authenticate(ws, session):
                return
            self.sessions.add(session)
            self._sessions_updated()
            self._log.info(
                "Device '%s' authenticated from %s", session.device_name, session.ip
            )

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
                self._parser.parse_and_execute(packet, session)

        except ConnectionClosedOK:
            pass  # clean disconnect
        except ConnectionClosedError as exc:
            self._log.warning(
                "Connection closed with error from %s: %s", addr, exc
            )
        except Exception as exc:
            self._log.error(
                "Unexpected error in handler for %s: %s", addr, exc
            )
        finally:
            if session in self.sessions:
                self.sessions.discard(session)
                self._sessions_updated()
            # A clipboard watch and a half-received file belong to this
            # socket, so they end with it, even when the same phone has
            # already reconnected on another.
            self._parser.session_closed(session)
            # A client can vanish mid-drag or mid-pinch; release anything held.
            # Only for authenticated sessions: an unauthenticated stranger
            # connecting and dropping must not be able to release a
            # legitimate user's held button or modifier.
            if session.authenticated:
                # A phone whose Wi-Fi blipped reconnects in seconds, but its
                # old half-open socket only times out 30-50 s later. That late
                # teardown must not switch off the laser the live session
                # turned back on, nor let go of keys it is holding.
                reconnected = any(
                    s.authenticated and s.device_id == session.device_id
                    for s in self.sessions
                )
                self._parser.on_client_disconnected(keep_device_state=reconnected)
            self._log.info("Client disconnected: %s:%s", addr[0], addr[1])


# ── Thread wrapper (drop-in replacement for ConnectionManager) ────────────────

class WebSocketServerThread:
    """
    Runs WebSocketServer inside a dedicated asyncio event loop
    on a daemon background thread.

    API is intentionally identical to the old ``ConnectionManager``:
      thread = WebSocketServerThread(parser, auth, host=..., port=...)
      thread.start()   # called from a daemon thread – blocks until stopped
      thread.stop()    # called from GUI thread – signals the loop to stop
    """

    def __init__(
        self,
        parser: CommandParser,
        auth: Authenticator,
        host: str = config.HOST,
        port: int = config.PORT,
        server_name: Optional[str] = None,
        on_ready: Optional[Callable[[int], None]] = None,
        on_sessions_changed: Optional[Callable[[], None]] = None,
    ) -> None:
        self._ws_server = WebSocketServer(
            parser, auth, host=host, port=port, server_name=server_name,
            on_ready=on_ready, on_sessions_changed=on_sessions_changed,
        )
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

    def disconnect_all(self) -> None:
        """Thread-safe: close every connected session."""
        loop = self._loop
        if loop and not loop.is_closed():
            loop.call_soon_threadsafe(self._ws_server.disconnect_all)

    def disconnect_device(self, device_id: str) -> None:
        """Thread-safe: close every session of one device."""
        loop = self._loop
        if loop and not loop.is_closed():
            loop.call_soon_threadsafe(self._ws_server.disconnect_device, device_id)

    def connected_device_ids(self) -> set[str]:
        """Thread-safe snapshot of authenticated device ids."""
        return self._ws_server.connected_device_ids()
