"""ServerController — the only GUI object that touches ``server/``.

Pages and the tray call its methods and listen to its signals. Server-side
events arrive on the server thread as plain callbacks; each one re-emits a
private Qt signal, and because this QObject lives on the GUI thread Qt
queues those emissions onto the GUI thread. Every public signal is
therefore emitted on the GUI thread, and no widget is ever touched from
another thread.

A ``generation`` counter tags each start, so late callbacks from a server
that has since been stopped are ignored. A server that only becomes ready
after it was stopped (stop raced start) shuts itself down from the ready
callback rather than lingering on the port.
"""

from __future__ import annotations

import socket
import threading
from dataclasses import dataclass, replace
from typing import Any, Callable, Optional
from urllib.parse import quote

from PySide6.QtCore import QObject, Signal

import config
from gui.settings_store import Settings
from server.action_executor import ActionExecutor
from server.auth import Authenticator, PinManager, TrustedDeviceStore
from server.broadcast import BroadcastService
from server.clipboard import ClipboardService
from server.file_receiver import FileReceiver
from server.command_parser import CommandParser
from server.ws_server import WebSocketServerThread
from utils.logger import get_logger


def _get_local_ip() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))   # no packet is sent; picks the LAN route
        return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


@dataclass(frozen=True)
class DeviceView:
    id: str
    name: str
    connected: bool
    paired_at: str
    last_seen: str


class ServerController(QObject):
    state_changed = Signal(str)      # "stopped" | "starting" | "running" | "error"
    pin_changed = Signal(str)
    devices_changed = Signal()
    device_paired = Signal(str)      # device name
    error = Signal(str)
    laser_changed = Signal(bool)     # the phone's Presentation tab laser
    file_received = Signal(str, str, int)   # saved name, full path, size

    # Server-thread → GUI-thread hops.
    _ready = Signal(int, int)        # generation, bound port
    _failed = Signal(int, str)       # generation, message
    _sessions = Signal()
    _paired = Signal(str)
    _pin = Signal(str)
    _laser = Signal(int, bool)       # generation, on
    _file_saved = Signal(str, str, int)

    def __init__(
        self,
        settings: Settings,
        trusted_path: str,
        executor_factory: Optional[Callable[[], Any]] = None,
        host: str = config.HOST,
        broadcast_factory: Optional[Callable[..., Any]] = None,
        parent: Optional[QObject] = None,
        clipboard_factory: Optional[Callable[[], Any]] = None,
        file_receiver_factory: Optional[Callable[..., Any]] = None,
    ) -> None:
        super().__init__(parent)
        self._log = get_logger("Controller")
        self._settings = settings
        self._host = host
        self._executor_factory = executor_factory or ActionExecutor
        self._broadcast_factory = broadcast_factory or BroadcastService
        self._clipboard_factory = clipboard_factory or ClipboardService
        self._file_receiver_factory = file_receiver_factory or FileReceiver

        self._store = TrustedDeviceStore(trusted_path)
        self._pins = PinManager(on_change=self._pin.emit)
        self._auth = Authenticator(
            self._store, self._pins, on_paired=lambda _id, name: self._paired.emit(name)
        )

        self._state = "stopped"
        self._generation = 0
        self._executor: Any = None
        self._thread: Optional[WebSocketServerThread] = None
        self._broadcast: Any = None
        self._clipboard: Any = None
        self._files: Any = None
        self._bound_port: Optional[int] = None

        self.local_ip = _get_local_ip()
        self.hostname = socket.gethostname()

        self._ready.connect(self._on_ready)
        self._failed.connect(self._on_failed)
        self._sessions.connect(self.devices_changed)
        self._paired.connect(self._on_paired)
        self._pin.connect(self.pin_changed)
        self._laser.connect(self._on_laser)
        self._file_saved.connect(self.file_received)

    # ── Properties ────────────────────────────────────────────────────────────

    @property
    def state(self) -> str:
        return self._state

    @property
    def settings(self) -> Settings:
        return self._settings

    @property
    def port(self) -> int:
        if self._state == "running" and self._bound_port is not None:
            return self._bound_port
        return self._settings.port

    @property
    def pin(self) -> str:
        return self._pins.pin

    @property
    def qr_text(self) -> str:
        return (f"rtp://{self.local_ip}:{self.port}"
                f"?pin={self.pin}&name={quote(self.hostname)}")

    # ── Lifecycle ─────────────────────────────────────────────────────────────

    def start(self) -> None:
        if self._state in ("starting", "running"):
            return
        self._generation += 1
        gen = self._generation
        self._pins.regenerate()

        holder: dict[str, WebSocketServerThread] = {}

        def on_ready(port: int) -> None:
            # Runs on the server thread. If stop() already superseded this
            # start, shut this server down instead of reporting it.
            if gen != self._generation:
                holder["thread"].stop()
                return
            self._ready.emit(gen, port)

        try:
            executor = self._executor_factory()
            executor.sensitivity = self._settings.sensitivity
            executor.on_laser_change = lambda on: self._laser.emit(gen, on)
            clipboard = self._clipboard_factory()
            # on_saved runs on the receiver's worker; the signal queues it
            # onto the GUI thread.
            files = self._file_receiver_factory(
                on_saved=lambda name, path, size, _device:
                    self._file_saved.emit(name, path, size))
            thread = WebSocketServerThread(
                CommandParser(executor, clipboard=clipboard, files=files), self._auth,
                host=self._host, port=self._settings.port,
                server_name=self.hostname,
                on_ready=on_ready, on_sessions_changed=self._sessions.emit,
            )
        except Exception as exc:
            self._log.error("Failed to build server: %s", exc)
            self._set_state("error")
            self.error.emit(f"{type(exc).__name__}: {exc}")
            return

        holder["thread"] = thread
        self._executor, self._thread = executor, thread
        self._clipboard = clipboard
        self._files = files
        self._set_state("starting")
        self._log.info("Starting server on port %d…", self._settings.port)

        def target() -> None:
            try:
                thread.start()
            except Exception as exc:
                self._failed.emit(gen, str(exc))

        threading.Thread(target=target, daemon=True, name="ServerThread").start()

    def stop(self) -> None:
        if self._state == "stopped":
            return
        self._generation += 1
        self._teardown()
        self._set_state("stopped")
        self.devices_changed.emit()
        self._log.info("Server stopped.")

    def _teardown(self) -> None:
        if self._thread is not None:
            self._thread.stop()
        if self._broadcast is not None:
            self._broadcast.stop()
        if self._executor is not None:
            # Synchronous: a held drag button or Ctrl must be released before
            # the process can exit.
            try:
                self._executor.release_all()
                self._executor.shutdown()
            except Exception as exc:
                self._log.error("Error releasing executor: %s", exc)
            # Directly, not via the executor's callback: the dot must go even
            # if release_all() failed part-way.
            self.laser_changed.emit(False)
        if self._clipboard is not None:
            try:
                self._clipboard.shutdown()
            except Exception as exc:
                self._log.error("Error stopping clipboard: %s", exc)
        if self._files is not None:
            try:
                self._files.shutdown()
            except Exception as exc:
                self._log.error("Error stopping file receiver: %s", exc)
        self._thread = self._broadcast = self._executor = None
        self._clipboard = self._files = None
        self._bound_port = None

    def _on_ready(self, gen: int, port: int) -> None:
        if gen != self._generation or self._state != "starting":
            return
        self._bound_port = port
        try:
            self._broadcast = self._broadcast_factory(
                server_ip=self.local_ip, server_port=port
            )
            self._broadcast.start()
        except Exception as exc:
            self._log.warning("LAN discovery unavailable: %s", exc)
            self._broadcast = None
        self._set_state("running")
        self._log.info("Server running on %s:%d", self.local_ip, port)
        self.devices_changed.emit()

    def _on_failed(self, gen: int, message: str) -> None:
        if gen != self._generation:
            return
        self._teardown()
        self._set_state("error")
        self._log.error("Server failed to start: %s", message)
        self.error.emit(message)

    def _on_laser(self, gen: int, on: bool) -> None:
        # A late "on" from a stopped server must not show the dot; a late
        # "off" is harmless, and dropping one could strand it on screen.
        if on and gen != self._generation:
            return
        self.laser_changed.emit(on)

    def _on_paired(self, name: str) -> None:
        self.device_paired.emit(name)
        self.devices_changed.emit()

    def _set_state(self, state: str) -> None:
        if state != self._state:
            self._state = state
            self.state_changed.emit(state)

    # ── Pairing / devices ─────────────────────────────────────────────────────

    def regenerate_pin(self) -> None:
        self._pins.regenerate()

    def _connected_ids(self) -> set[str]:
        return self._thread.connected_device_ids() if self._thread else set()

    def connected_count(self) -> int:
        return len(self._connected_ids())

    def devices(self) -> list[DeviceView]:
        connected = self._connected_ids()
        views = [
            DeviceView(
                id=dev_id,
                name=rec.get("name", "") or "Unnamed phone",
                connected=dev_id in connected,
                paired_at=rec.get("paired_at", ""),
                last_seen=rec.get("last_seen", ""),
            )
            for dev_id, rec in self._store.all().items()
        ]
        views.sort(key=lambda v: v.last_seen, reverse=True)
        views.sort(key=lambda v: not v.connected)   # stable: connected first
        return views

    def disconnect_device(self, device_id: str) -> None:
        if self._thread is not None:
            self._thread.disconnect_device(device_id)

    def forget_device(self, device_id: str) -> None:
        self._store.remove(device_id)
        self.disconnect_device(device_id)
        self._log.info("Forgot device %s", device_id)
        self.devices_changed.emit()

    def forget_all(self) -> None:
        self._store.clear()
        if self._thread is not None:
            self._thread.disconnect_all()
        self._log.info("All trusted devices forgotten")
        self.devices_changed.emit()

    # ── Settings ──────────────────────────────────────────────────────────────

    def set_sensitivity(self, value: float) -> None:
        self._settings = replace(self._settings, sensitivity=value)
        if self._executor is not None:
            self._executor.sensitivity = value

    def apply_settings(self, new: Settings) -> bool:
        """Adopt *new*; True when the port changed while running (restart needed)."""
        restart = self._state == "running" and new.port != self._settings.port
        self._settings = new
        if self._executor is not None:
            self._executor.sensitivity = new.sensitivity
        return restart
