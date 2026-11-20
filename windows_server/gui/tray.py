"""System tray icon: open the window, start/stop the server, quit."""

from __future__ import annotations

import os

from PySide6.QtCore import Signal
from PySide6.QtGui import QAction, QIcon
from PySide6.QtWidgets import QMenu, QSystemTrayIcon

from gui.paths import resource_path
from gui.widgets.status_pill import TEXT as STATE_TEXT


class TrayIcon(QSystemTrayIcon):
    open_requested = Signal()
    quit_requested = Signal()

    def __init__(self, controller, parent=None) -> None:
        super().__init__(parent)
        self._c = controller
        for name in ("icon.ico", "icon.png"):
            path = resource_path(name)
            if os.path.exists(path):
                self.setIcon(QIcon(path))
                break

        menu = QMenu()
        self._open = QAction("Open Remote Touchpad", menu)
        self._open.setObjectName("openAction")
        self._open.triggered.connect(self.open_requested)
        self._toggle = QAction("Start server", menu)
        self._toggle.setObjectName("toggleServerAction")
        self._toggle.triggered.connect(self._toggle_server)
        self._quit = QAction("Quit", menu)
        self._quit.setObjectName("quitAction")
        self._quit.triggered.connect(self.quit_requested)
        menu.addAction(self._open)
        menu.addSeparator()
        menu.addAction(self._toggle)
        menu.addSeparator()
        menu.addAction(self._quit)
        self._menu = menu   # keep a Python reference; the tray doesn't own it
        self.setContextMenu(menu)

        self.activated.connect(self._on_activated)
        controller.state_changed.connect(self._refresh)
        self._refresh(controller.state)

    def _on_activated(self, reason) -> None:
        if reason in (QSystemTrayIcon.ActivationReason.Trigger,
                      QSystemTrayIcon.ActivationReason.DoubleClick):
            self.open_requested.emit()

    def _toggle_server(self) -> None:
        if self._c.state in ("running", "starting"):
            self._c.stop()
        else:
            self._c.start()

    def _refresh(self, state: str) -> None:
        self._toggle.setText("Stop server" if state in ("running", "starting")
                             else "Start server")
        self._toggle.setEnabled(state != "starting")
        self.setToolTip(f"Remote Touchpad — {STATE_TEXT.get(state, state)}")
