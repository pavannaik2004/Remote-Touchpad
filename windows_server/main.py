# -------------------------------------------------
# main.py  -  Application entry point (CLI / headless)
# -------------------------------------------------
"""
Remote Touchpad - Windows Server (WebSocket)
============================================
Starts a WebSocket server on the configured HOST:PORT, broadcasts
the server IP via UDP so the Flutter app can auto-discover it, then
continuously processes touchpad commands until the user presses
Ctrl+C or the process is terminated.

Usage
-----
  python main.py                   # default port 5000
  python main.py --port 9090       # custom port

Protocol
--------
  All commands are JSON text frames sent over a persistent WebSocket.
  See server/command_parser.py for the full packet specification.

Packaging
---------
  pyinstaller build.spec           # produces dist/RemoteTouchpad.exe
"""

from __future__ import annotations

import argparse
import asyncio
import os
import socket
import sys

# Force line-buffered stdout so logs are visible everywhere
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

import config
from server.action_executor import ActionExecutor
from server.auth import Authenticator, PinManager, TrustedDeviceStore
from server.broadcast import BroadcastService
from server.clipboard import ClipboardService
from server.file_receiver import FileReceiver
from server.command_parser import CommandParser
from server.ws_server import WebSocketServer
from utils.logger import get_logger


def _get_local_ip() -> str:
    """Return the primary LAN IP (not 127.0.0.1)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="RemoteTouchpad",
        description="Remote Touchpad Windows Server (WebSocket)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=config.PORT,
        help=f"WebSocket port to listen on (default: {config.PORT})",
    )
    parser.add_argument(
        "--host",
        type=str,
        default=config.HOST,
        help=f"Host/IP to bind to (default: {config.HOST})",
    )
    return parser.parse_args()


def _trusted_file() -> str:
    """trusted_devices.json lives next to the exe (frozen) or this script."""
    base = (os.path.dirname(sys.executable) if getattr(sys, "frozen", False)
            else os.path.dirname(os.path.abspath(__file__)))
    return os.path.join(base, "trusted_devices.json")


async def _run_server(host: str, port: int, executor: ActionExecutor,
                      auth: Authenticator, clipboard: ClipboardService,
                      files: FileReceiver) -> None:
    """Async entry point: build the chain and run the WS server forever."""
    parser = CommandParser(executor, clipboard=clipboard, files=files)
    server = WebSocketServer(parser, auth, host=host, port=port)
    await server.start()


def main() -> None:
    log = get_logger("Main")
    args = parse_args()

    local_ip = _get_local_ip()
    pins = PinManager()
    auth = Authenticator(TrustedDeviceStore(_trusted_file()), pins)

    log.info("=" * 50)
    log.info("  Remote Touchpad Server (WebSocket)  ")
    log.info("=" * 50)
    log.info("Local IP  : %s", local_ip)
    log.info("WS address: ws://%s:%d", local_ip, args.port)
    log.info("PIN       : %s %s  (new phones enter this once to pair)",
             pins.pin[:3], pins.pin[3:])
    log.info("Open your mobile app and tap 'Scan' or enter the IP above.")
    log.info("Press Ctrl+C to stop.")

    executor = ActionExecutor()
    clipboard = ClipboardService()
    files = FileReceiver()   # logs each received file

    # UDP broadcast runs on a daemon thread so the phone can auto-discover
    broadcast = BroadcastService(
        server_ip=local_ip,
        server_port=args.port,
    )
    broadcast.start()

    try:
        asyncio.run(_run_server(host=args.host, port=args.port, executor=executor,
                                auth=auth, clipboard=clipboard, files=files))
    except KeyboardInterrupt:
        log.info("Shutdown requested by user (Ctrl+C).")
    except OSError as exc:
        log.critical("Cannot bind to %s:%d - %s", args.host, args.port, exc)
        log.critical("Is another instance already running on that port?")
    finally:
        broadcast.stop()
        clipboard.shutdown()
        files.shutdown()
        executor.release_all()
        executor.shutdown()
        log.info("Server exited.")


if __name__ == "__main__":
    main()
