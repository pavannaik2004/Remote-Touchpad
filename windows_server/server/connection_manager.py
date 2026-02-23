# ─────────────────────────────────────────────
# server/connection_manager.py  –  TCP lifecycle
# ─────────────────────────────────────────────
"""
ConnectionManager owns the TCP socket and its entire lifecycle:

  bind → listen → accept → read loop → reconnect

Design choices
--------------
* Single-client model – only one phone connects at a time.
  After a client disconnects, the server goes back to listening
  so the phone can reconnect without restarting the server.

* Streaming framing – TCP is a byte stream, not a message stream.
  Incoming bytes are accumulated in a string buffer and sliced on
  every newline ('\\n') to produce complete command lines.

* Daemon thread – the client read loop runs on a daemon thread so
  the process exits cleanly when main() returns (e.g. Ctrl+C).

* Graceful shutdown – call stop() from any thread; it sets the
  _running flag and closes the server socket, which unblocks the
  accept() call in the accept loop.
"""

from __future__ import annotations

import socket
import threading

import config
from server.command_parser import CommandParser
from utils.logger import get_logger


class ConnectionManager:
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
        self._server_socket: socket.socket | None = None
        self._client_socket: socket.socket | None = None
        self._running: bool = False

    # ── Lifecycle ────────────────────────────────────────────────────────────

    def start(self) -> None:
        """Bind the socket and enter the accept loop (blocking)."""
        self._server_socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        # Allows re-use of the port immediately after a server restart
        self._server_socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._server_socket.bind((self._host, self._port))
        self._server_socket.listen(1)
        self._running = True
        self._log.info("Server listening on %s:%d", self._host, self._port)

        self._accept_loop()

    def stop(self) -> None:
        """Signal the server to stop and close all sockets immediately."""
        self._running = False
        # Close the active client socket first so the client thread unblocks
        # instantly and client_thread.join() in _accept_loop returns quickly.
        if self._client_socket:
            try:
                self._client_socket.close()
            except OSError:
                pass
        if self._server_socket:
            try:
                self._server_socket.close()
            except OSError:
                pass
        self._log.info("Server stopped.")

    # ── Accept loop ───────────────────────────────────────────────────────────

    def _accept_loop(self) -> None:
        """Wait for clients in a loop, handling one at a time."""
        while self._running:
            try:
                self._log.info("Waiting for a connection…")
                client_sock, addr = self._server_socket.accept()  # blocks
            except OSError:
                # Socket closed by stop() – exit cleanly
                if self._running:
                    self._log.error("Server socket error; shutting down.")
                break

            self._log.info("Client connected: %s:%d", *addr)

            # Track the client socket so stop() can close it immediately.
            # Run the client's read loop on a daemon thread.
            # join() blocks the accept loop so only one client is active.
            self._client_socket = client_sock
            client_thread = threading.Thread(
                target=self._client_loop,
                args=(client_sock, addr),
                daemon=True,
                name=f"client-{addr[0]}:{addr[1]}",
            )
            client_thread.start()
            client_thread.join()  # wait for disconnect before re-listening
            self._client_socket = None

            self._log.info("Client disconnected: %s:%d", *addr)

    # ── Client read loop ──────────────────────────────────────────────────────

    def _client_loop(self, sock: socket.socket, addr: tuple[str, int]) -> None:
        """
        Continuously read bytes from the connected client.
        Accumulate them into a buffer and dispatch complete lines to the parser.
        """
        buffer: str = ""

        try:
            sock.settimeout(None)  # blocking recv – lowest possible overhead

            while self._running:
                try:
                    chunk = sock.recv(config.BUFFER_SIZE)
                except ConnectionResetError:
                    self._log.warning("Connection reset by %s:%d", *addr)
                    break

                if not chunk:
                    # Peer closed the connection gracefully
                    break

                buffer += chunk.decode("utf-8", errors="ignore")

                # Dispatch every complete newline-terminated command
                while "\n" in buffer:
                    line, buffer = buffer.split("\n", 1)
                    self._parser.parse_and_execute(line)

        except Exception as exc:
            self._log.error("Client loop error (%s:%d): %s", *addr, exc)
        finally:
            sock.close()
