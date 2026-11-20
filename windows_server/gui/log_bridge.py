"""logging → Qt, safely across threads.

Records are emitted from the server thread, the move loop and the GUI
thread alike. The handler only formats the record and emits a Qt signal;
because the emitter QObject lives on the GUI thread, Qt queues emissions
from other threads onto it. No widget is touched outside the GUI thread.
"""

from __future__ import annotations

import logging

from PySide6.QtCore import QObject, Signal

FORMAT = "[%(asctime)s]  %(levelname)-8s  %(name)s › %(message)s"
DATEFMT = "%H:%M:%S"


class LogEmitter(QObject):
    record = Signal(int, str)   # levelno, formatted text


class QtLogHandler(logging.Handler):
    def __init__(self, level: int = logging.DEBUG) -> None:
        super().__init__(level)
        self.emitter = LogEmitter()
        self.setFormatter(logging.Formatter(FORMAT, DATEFMT))

    def emit(self, record: logging.LogRecord) -> None:
        try:
            self.emitter.record.emit(record.levelno, self.format(record))
        except RuntimeError:
            pass   # emitter already deleted during shutdown
        except Exception:
            self.handleError(record)


def install_log_bridge() -> QtLogHandler:
    """Create a QtLogHandler on the calling (GUI) thread and attach it to root."""
    handler = QtLogHandler()
    logging.getLogger().addHandler(handler)
    return handler
