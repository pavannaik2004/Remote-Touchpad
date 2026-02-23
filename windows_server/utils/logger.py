# ─────────────────────────────────────────────
# utils/logger.py  –  Shared logging factory
# ─────────────────────────────────────────────
import logging
import sys

import config


def get_logger(name: str) -> logging.Logger:
    """
    Return a named logger configured for console output.

    Calling get_logger() multiple times with the same *name*
    always returns the same logger instance; handlers are only
    attached once, preventing duplicate log lines.
    """
    logger = logging.getLogger(name)

    if not logger.handlers:
        level = getattr(logging, config.LOG_LEVEL.upper(), logging.DEBUG)
        logger.setLevel(level)

        # In a PyInstaller windowed exe (frozen=True) there is no real stdout.
        # Skip the StreamHandler and propagate to root so the GUI's
        # TkLogHandler (attached to the root logger) receives all records.
        # In CLI / dev mode add a StreamHandler and stop propagation to
        # avoid duplicate lines in the terminal.
        is_frozen = getattr(sys, "frozen", False)
        if not is_frozen:
            handler = logging.StreamHandler(sys.stdout)
            handler.setLevel(level)
            try:
                handler.stream.reconfigure(line_buffering=True)
            except AttributeError:
                pass
            formatter = logging.Formatter(
                fmt=config.LOG_FORMAT,
                datefmt=config.LOG_DATE_FORMAT,
            )
            handler.setFormatter(formatter)
            logger.addHandler(handler)
            logger.propagate = False  # terminal already sees it — don't double-print
        else:
            logger.propagate = True   # let records bubble up to root → TkLogHandler

    return logger
