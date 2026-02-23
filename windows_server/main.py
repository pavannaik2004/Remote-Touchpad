# ─────────────────────────────────────────────
# main.py  –  Application entry point
# ─────────────────────────────────────────────
"""
Remote Touchpad – Windows Server
=================================
Starts a TCP server on the configured HOST:PORT, waits for the
Flutter app to connect, then continuously processes touchpad
commands until the user presses Ctrl+C or the process is terminated.

Usage
-----
  python main.py                   # default port 8080
  python main.py --port 9090       # custom port

Packaging
---------
  pyinstaller build.spec           # produces dist/RemoteTouchpad.exe
"""

from __future__ import annotations

import argparse
import sys

# Force line-buffered stdout so logs are visible in all environments
# (background terminals, redirected output, PyInstaller .exe console)
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

import config
from server.action_executor import ActionExecutor
from server.command_parser import CommandParser
from server.connection_manager import ConnectionManager
from utils.logger import get_logger


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="RemoteTouchpad",
        description="Remote Touchpad Windows Server",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=config.PORT,
        help=f"TCP port to listen on (default: {config.PORT})",
    )
    parser.add_argument(
        "--host",
        type=str,
        default=config.HOST,
        help=f"Host/IP to bind to (default: {config.HOST})",
    )
    return parser.parse_args()


def main() -> None:
    log = get_logger("Main")

    args = parse_args()

    log.info("=" * 50)
    log.info("  Remote Touchpad Server  ")
    log.info("=" * 50)
    log.info("Binding to %s:%d", args.host, args.port)
    log.info("Press Ctrl+C to stop the server.")

    # Wire up the dependency chain
    executor = ActionExecutor()
    parser = CommandParser(executor)
    manager = ConnectionManager(parser, host=args.host, port=args.port)

    try:
        manager.start()  # blocks until stop() is called or KeyboardInterrupt
    except KeyboardInterrupt:
        log.info("Shutdown requested by user (Ctrl+C).")
    except OSError as exc:
        log.critical("Cannot bind to %s:%d – %s", args.host, args.port, exc)
        log.critical("Is another instance already running on that port?")
        sys.exit(1)
    except Exception as exc:
        log.critical("Fatal error: %s", exc, exc_info=True)
        sys.exit(1)
    finally:
        manager.stop()
        log.info("Server shut down cleanly.")


if __name__ == "__main__":
    main()
