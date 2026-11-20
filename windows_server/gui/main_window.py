"""Main window: sidebar navigation over a stack of pages."""

from __future__ import annotations

import os
from typing import Callable

from PySide6.QtCore import Signal
from PySide6.QtGui import QCloseEvent, QIcon
from PySide6.QtWidgets import (
    QHBoxLayout, QLabel, QListWidget, QMainWindow, QStackedWidget,
    QSystemTrayIcon, QVBoxLayout, QWidget,
)

from gui.pages.devices import DevicesPage
from gui.log_bridge import QtLogHandler
from gui.pages.home import HomePage
from gui.pages.logs import LogsPage
from gui.pages.settings import SettingsPage
from gui.paths import resource_path
from gui.settings_store import Settings

PAGE_NAMES = ["Home", "Devices", "Settings", "Logs"]


class MainWindow(QMainWindow):
    quit_requested = Signal()     # window closed and the app should exit
    hidden_to_tray = Signal()     # window closed but the app keeps running

    def __init__(self, controller, settings_saver: Callable[[Settings], None],
                 log_handler=None, parent=None) -> None:
        super().__init__(parent)
        self._c = controller
        self._saver = settings_saver
        self.setWindowTitle("Remote Touchpad")
        self.resize(860, 560)
        self.setMinimumSize(720, 480)
        icon = resource_path("icon.png")
        if os.path.exists(icon):
            self.setWindowIcon(QIcon(icon))

        central = QWidget()
        layout = QHBoxLayout(central)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(0)

        side = QWidget()
        side.setObjectName("sidebarColumn")
        side.setFixedWidth(176)
        side_layout = QVBoxLayout(side)
        side_layout.setContentsMargins(0, 0, 0, 0)
        side_layout.setSpacing(0)
        title = QLabel("Remote Touchpad")
        title.setObjectName("appTitle")
        side_layout.addWidget(title)
        self._sidebar = QListWidget()
        self._sidebar.setObjectName("sidebar")
        self._sidebar.addItems(PAGE_NAMES)
        side_layout.addWidget(self._sidebar, 1)
        layout.addWidget(side)

        self._pages = QStackedWidget()
        self._pages.setObjectName("pages")
        self._pages.addWidget(self._make_home())
        for page in self._make_other_pages(log_handler):
            self._pages.addWidget(page)
        layout.addWidget(self._pages, 1)

        self._sidebar.currentRowChanged.connect(self._pages.setCurrentIndex)
        self._sidebar.setCurrentRow(0)
        self.setCentralWidget(central)

    def _make_home(self) -> QWidget:
        home = HomePage(self._c)
        home.open_devices.connect(lambda: self.show_page("Devices"))
        return home

    def _make_other_pages(self, log_handler) -> list[QWidget]:
        # Without a bridge (e.g. in tests) the Logs page gets a handler that
        # is not attached to logging, so it simply stays empty.
        return [
            DevicesPage(self._c),
            SettingsPage(self._c, self._saver),
            LogsPage(log_handler or QtLogHandler()),
        ]

    def show_page(self, name: str) -> None:
        self._sidebar.setCurrentRow(PAGE_NAMES.index(name))

    def show_and_raise(self) -> None:
        self.showNormal()
        self.raise_()
        self.activateWindow()

    def closeEvent(self, event: QCloseEvent) -> None:
        # Hide to the tray only when there *is* a tray; otherwise closing
        # would leave an invisible process with no way back in.
        if self._c.settings.close_to_tray and QSystemTrayIcon.isSystemTrayAvailable():
            event.ignore()
            self.hide()
            self.hidden_to_tray.emit()
        else:
            event.accept()
            self.quit_requested.emit()
