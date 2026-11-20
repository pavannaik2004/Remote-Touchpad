"""One server window per user.

A second launch (e.g. double-clicking the shortcut while the app hides in
the tray) asks the running instance to show its window, then exits. Two
copies would fight over the WebSocket port and both hold the mouse.

On Windows, ``QLocalServer`` names are named pipes, and two servers *can*
listen on the same name, so ownership is decided by trying to connect
first rather than by ``listen()`` failing.
"""

from __future__ import annotations

from typing import Optional

from PySide6.QtCore import Signal
from PySide6.QtNetwork import QLocalServer, QLocalSocket

_SHOW = b"show"


class InstanceServer(QLocalServer):
    show_requested = Signal()

    def __init__(self, parent=None) -> None:
        super().__init__(parent)
        self.newConnection.connect(self._on_connection)

    def _on_connection(self) -> None:
        # Read synchronously: the notifier writes and disconnects at once, and
        # on Windows pipes a readyRead after that disconnect may never arrive.
        # The short wait only happens when a second copy is launched.
        while self.hasPendingConnections():
            sock = self.nextPendingConnection()
            if not sock.bytesAvailable():
                sock.waitForReadyRead(500)
            data = bytes(sock.readAll()).strip()
            sock.close()
            sock.deleteLater()
            if data == _SHOW:
                self.show_requested.emit()


def _someone_listening(name: str) -> bool:
    sock = QLocalSocket()
    sock.connectToServer(name)
    ok = sock.waitForConnected(300)
    sock.abort()
    return ok


def acquire(name: str) -> Optional[InstanceServer]:
    """Become the single instance, or return None if one already runs."""
    if _someone_listening(name):
        return None
    QLocalServer.removeServer(name)   # clears a stale socket after a crash (no-op on Windows)
    server = InstanceServer()
    if not server.listen(name):
        return None
    return server


def notify_existing(name: str) -> bool:
    """Ask the running instance to show its window."""
    sock = QLocalSocket()
    sock.connectToServer(name)
    if not sock.waitForConnected(1000):
        return False
    sock.write(_SHOW)
    sock.flush()
    sock.waitForBytesWritten(1000)
    sock.disconnectFromServer()
    return True
