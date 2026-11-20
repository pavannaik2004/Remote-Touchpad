# ─────────────────────────────────────────────
# utils/logger.py  –  Shared logging factory
# ─────────────────────────────────────────────
"""
Every module logs through ``get_logger(name)``.

Named loggers carry no handlers of their own and always propagate to the
root logger. Output is attached at the root, once:

* From source (not frozen): one stdout handler on the root logger.
* Always: the GUI installs ``gui.log_bridge.QtLogHandler`` on the root
  logger, so the Logs page sees every record in both modes.

The root logger's own level is left alone, so third-party libraries
(websockets, PIL…) still only surface WARNING and above.
"""

import logging
import sys

import config

_LEVEL = getattr(logging, config.LOG_LEVEL.upper(), logging.DEBUG)
_root_configured = False


class _CurrentStdoutHandler(logging.StreamHandler):
    """Writes to whatever ``sys.stdout`` is *now*, not at creation time.

    main_gui.py may swap stdout for devnull, and test capture swaps it per
    test; binding the stream once would write to a stale object.
    """

    @property
    def stream(self):  # type: ignore[override]
        return sys.stdout

    @stream.setter
    def stream(self, _value) -> None:
        pass


def _configure_root() -> None:
    global _root_configured
    if _root_configured:
        return
    _root_configured = True
    if getattr(sys, "frozen", False):
        return   # windowed exe: no console; the GUI handler is the output
    handler = _CurrentStdoutHandler()
    handler.setLevel(_LEVEL)
    handler.setFormatter(logging.Formatter(
        fmt=config.LOG_FORMAT, datefmt=config.LOG_DATE_FORMAT,
    ))
    logging.getLogger().addHandler(handler)


def get_logger(name: str) -> logging.Logger:
    """Return the named logger, configured to propagate to the root."""
    _configure_root()
    logger = logging.getLogger(name)
    logger.setLevel(_LEVEL)
    logger.propagate = True
    return logger
