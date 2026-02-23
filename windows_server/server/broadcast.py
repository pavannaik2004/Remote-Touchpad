# ─────────────────────────────────────────────────────────────────
# server/broadcast.py  –  UDP LAN discovery beacon
# ─────────────────────────────────────────────────────────────────
"""
BroadcastService sends a small UDP packet to the LAN broadcast
address every BROADCAST_INTERVAL seconds so the Flutter mobile app
can discover the server without the user typing an IP manually.

Packet format (plain UTF-8):
  REMOTE_TOUCHPAD:<server_ip>:<tcp_port>

  e.g.  REMOTE_TOUCHPAD:192.168.1.42:5000

The mobile app listens on UDP port BROADCAST_PORT and parses
this string to show the server in a "Nearby servers" scan list.

Design notes
------------
* Runs entirely on a daemon thread – never blocks the GUI.
* Safe to call stop() multiple times.
* The sending socket SO_BROADCAST permission is set once at startup.
"""

from __future__ import annotations

import socket
import threading
import time

import config
from utils.logger import get_logger

BEACON_PREFIX = "REMOTE_TOUCHPAD"


class BroadcastService:
    def __init__(
        self,
        server_ip: str,
        server_port: int = config.PORT,
        broadcast_port: int = config.BROADCAST_PORT,
        interval: float = config.BROADCAST_INTERVAL,
    ) -> None:
        self._ip             = server_ip
        self._server_port    = server_port
        self._broadcast_port = broadcast_port
        self._interval       = interval
        self._running        = False
        self._thread: threading.Thread | None = None
        self._log            = get_logger(self.__class__.__name__)

    # ── Lifecycle ────────────────────────────────────────────────────────────

    def start(self) -> None:
        if self._running:
            return
        self._running = True
        self._thread = threading.Thread(
            target=self._loop,
            daemon=True,
            name="BroadcastThread",
        )
        self._thread.start()
        self._log.info(
            "Broadcast beacon started — announcing %s:%d on UDP port %d every %.0fs",
            self._ip, self._server_port, self._broadcast_port, self._interval,
        )

    def stop(self) -> None:
        self._running = False
        self._log.info("Broadcast beacon stopped.")

    # ── Broadcast loop ───────────────────────────────────────────────────────

    def _loop(self) -> None:
        message = f"{BEACON_PREFIX}:{self._ip}:{self._server_port}".encode("utf-8")

        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.settimeout(1.0)

        try:
            while self._running:
                try:
                    sock.sendto(message, ("255.255.255.255", self._broadcast_port))
                    self._log.debug("Beacon → 255.255.255.255:%d  %s",
                                    self._broadcast_port, message.decode())
                except OSError as exc:
                    self._log.warning("Beacon send error: %s", exc)

                # Sleep in small chunks so stop() is responsive
                for _ in range(int(self._interval / 0.1)):
                    if not self._running:
                        break
                    time.sleep(0.1)
        finally:
            sock.close()
