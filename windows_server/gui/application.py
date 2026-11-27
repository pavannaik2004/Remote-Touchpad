"""Application wiring: QApplication, single instance, window, tray, quit path.

``AppShell`` holds the controller, window and tray and owns every
cross-cutting reaction (quit, error surfacing, tray notifications), so it
can be tested without a real event loop. ``run()`` adds the process-level
pieces: the QApplication, theme, single-instance lock, logging bridge,
settings file and ``--minimized``.
"""

from __future__ import annotations

import os
import subprocess
import sys
import traceback
from typing import Callable, Optional

from PySide6.QtCore import QTimer
from PySide6.QtWidgets import QApplication, QMessageBox, QSystemTrayIcon

import config
from gui import single_instance
from gui.controller import ServerController
from gui.laser_overlay import LaserOverlay
from gui.log_bridge import install_log_bridge
from gui.main_window import MainWindow
from gui.paths import SETTINGS_FILE, TRUSTED_FILE
from gui.settings_store import Settings, load_settings, save_settings
from gui.theme import apply_theme
from gui.tray import TrayIcon
from server.file_receiver import format_size
from utils.logger import get_logger

INSTANCE_NAME = f"RemoteTouchpad-{os.environ.get('USERNAME', 'user')}"


def reveal_in_explorer(path: str) -> None:
    """Open Explorer on the folder with ``path`` selected."""
    try:
        subprocess.Popen(f'explorer /select,"{os.path.normpath(path)}"')
    except OSError as exc:
        get_logger("AppShell").warning("Could not open Explorer: %s", exc)


class AppShell:
    def __init__(self, controller: ServerController,
                 saver: Callable[[Settings], None],
                 quit_fn: Callable[[], None],
                 log_handler=None) -> None:
        self.controller = controller
        self._quit_fn = quit_fn
        self._quitting = False
        self._told_about_tray = False

        self.window = MainWindow(controller, settings_saver=saver, log_handler=log_handler)
        self.tray = TrayIcon(controller)
        # Owned by the window, so Qt (not the garbage collector) ends its life.
        self.laser = LaserOverlay(parent=self.window)
        controller.laser_changed.connect(self.laser.set_on)

        self.window.quit_requested.connect(self.quit)
        self.window.hidden_to_tray.connect(self._on_hidden_to_tray)
        self.tray.open_requested.connect(self.window.show_and_raise)
        self.tray.quit_requested.connect(self.quit)
        controller.device_paired.connect(self._on_paired)
        controller.file_received.connect(self._on_file_received)
        # Clicking a balloon opens the received file's folder, but only if
        # the balloon on screen is the file one.
        self._reveal_path: Optional[str] = None
        self.tray.messageClicked.connect(self._on_message_clicked)
        controller.error.connect(self._on_error)

        if QSystemTrayIcon.isSystemTrayAvailable():
            self.tray.show()

    def quit(self) -> None:
        if self._quitting:
            return
        self._quitting = True
        self.laser.dispose()
        # Synchronous release of any held mouse button / Ctrl happens in stop().
        self.controller.stop()
        self.tray.hide()
        self._quit_fn()

    def _on_hidden_to_tray(self) -> None:
        if not self._told_about_tray:
            self._told_about_tray = True
            self._notify(
                "Still running",
                "Remote Touchpad keeps running in the tray. "
                "Right-click the icon to quit.",
            )

    def _on_paired(self, name: str) -> None:
        self._notify("Phone paired", f"{name} can now control this PC")

    def _on_file_received(self, name: str, path: str, size: int) -> None:
        self._notify("File received", f"{name} ({format_size(size)})", reveal=path)

    def _on_message_clicked(self) -> None:
        if self._reveal_path is not None:
            reveal_in_explorer(self._reveal_path)

    def _notify(self, title: str, text: str,
                icon: QSystemTrayIcon.MessageIcon = QSystemTrayIcon.MessageIcon.Information,
                reveal: Optional[str] = None) -> None:
        self._reveal_path = reveal
        self.tray.showMessage(title, text, icon)

    def _on_error(self, message: str) -> None:
        if self.window.isVisible():
            QMessageBox.critical(self.window, "Server didn't start", message)
        else:
            self._notify("Server didn't start", message,
                         QSystemTrayIcon.MessageIcon.Warning)


def run(argv: list[str]) -> int:
    minimized = "--minimized" in argv
    app = QApplication.instance() or QApplication(argv)
    app.setApplicationName("Remote Touchpad")
    app.setQuitOnLastWindowClosed(False)   # the tray keeps us alive

    lock = single_instance.acquire(INSTANCE_NAME)
    if lock is None:
        single_instance.notify_existing(INSTANCE_NAME)
        return 0

    apply_theme(app)
    handler = install_log_bridge()
    log = get_logger("GUI")

    def excepthook(exc_type, exc, tb) -> None:
        log.error("Unhandled error: %s",
                  "".join(traceback.format_exception(exc_type, exc, tb)).rstrip())
    sys.excepthook = excepthook

    settings = load_settings(SETTINGS_FILE)
    controller = ServerController(settings, TRUSTED_FILE)

    def saver(s: Settings) -> None:
        save_settings(s, SETTINGS_FILE)

    shell = AppShell(controller, saver, quit_fn=app.quit, log_handler=handler)
    lock.show_requested.connect(shell.window.show_and_raise)
    app.aboutToQuit.connect(controller.stop)   # belt and braces: always release inputs

    log.info("Remote Touchpad ready. Local IP: %s", controller.local_ip)
    log.info("Settings: %s", SETTINGS_FILE)
    log.info("Discovery broadcasts on UDP %d", config.BROADCAST_PORT)

    if not minimized:
        shell.window.show()
    if settings.auto_start:
        QTimer.singleShot(0, controller.start)
    return app.exec()
