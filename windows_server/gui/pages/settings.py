"""Settings: port, sensitivity, startup behaviour."""

from __future__ import annotations

from typing import Callable, Optional, Tuple

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QCheckBox, QFormLayout, QHBoxLayout, QLabel, QMessageBox, QPushButton,
    QScrollArea, QSlider, QSpinBox, QVBoxLayout, QWidget,
)

from gui.settings_store import PORT_MAX, PORT_MIN, Settings
from gui.widgets.card import Card

StartupOps = Tuple[Callable[[], bool], Callable[[], bool], Callable[[], bool]]


def _default_startup() -> StartupOps:
    from utils.windows_registry import disable_startup, enable_startup, is_startup_enabled
    return (is_startup_enabled, enable_startup, disable_startup)


def _section(title: str) -> Card:
    card = Card(margins=18, spacing=10)
    head = QLabel(title)
    head.setStyleSheet("font-weight: 600;")
    card.body.addWidget(head)
    return card


def _hint(text: str) -> QLabel:
    lbl = QLabel(text)
    lbl.setProperty("role", "muted")
    lbl.setWordWrap(True)
    return lbl


class SettingsPage(QWidget):
    def __init__(self, controller, saver: Callable[[Settings], None],
                 startup: Optional[StartupOps] = None, parent=None) -> None:
        super().__init__(parent)
        self._c = controller
        self._saver = saver
        self._is_enabled, self._enable, self._disable = startup or _default_startup()
        s = controller.settings

        outer = QVBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        content = QWidget()
        root = QVBoxLayout(content)
        root.setContentsMargins(28, 24, 28, 20)
        root.setSpacing(14)
        scroll.setWidget(content)
        outer.addWidget(scroll)

        title = QLabel("Settings")
        title.setObjectName("pageTitle")
        root.addWidget(title)

        # ── Connection ───────────────────────────────────────────────────────
        conn = _section("Connection")
        form = QFormLayout()
        form.setLabelAlignment(Qt.AlignmentFlag.AlignLeft)
        self._port = QSpinBox()
        self._port.setObjectName("portSpin")
        self._port.setRange(PORT_MIN, PORT_MAX)
        self._port.setValue(min(max(s.port, PORT_MIN), PORT_MAX))
        self._port.setFixedWidth(110)
        form.addRow("Port", self._port)
        conn.body.addLayout(form)
        conn.body.addWidget(_hint("Phones connect to this port. "
                                  "Windows Firewall must allow it."))
        root.addWidget(conn)

        # ── Touchpad ─────────────────────────────────────────────────────────
        pad = _section("Touchpad")
        row = QHBoxLayout()
        row.addWidget(QLabel("Pointer speed"))
        self._sens = QSlider(Qt.Orientation.Horizontal)
        self._sens.setObjectName("sensitivitySlider")
        self._sens.setRange(2, 30)
        self._sens.setValue(round(s.sensitivity * 10))
        row.addWidget(self._sens, 1)
        self._sens_value = QLabel()
        self._sens_value.setObjectName("sensitivityValue")
        self._sens_value.setMinimumWidth(40)
        row.addWidget(self._sens_value)
        pad.body.addLayout(row)
        pad.body.addWidget(_hint("Applies immediately. The phone app has its own "
                                 "speed setting too; the two multiply."))
        self._sens.valueChanged.connect(self._on_sensitivity)
        self._show_sensitivity()
        root.addWidget(pad)

        # ── Startup ──────────────────────────────────────────────────────────
        start = _section("Startup")
        self._auto_start = QCheckBox("Start the server when the app opens")
        self._auto_start.setObjectName("autoStartCheck")
        self._auto_start.setChecked(s.auto_start)
        self._launch = QCheckBox("Open Remote Touchpad when I sign in to Windows")
        self._launch.setObjectName("launchWithWindowsCheck")
        self._launch.setChecked(bool(self._is_enabled()))
        self._tray = QCheckBox("Keep running in the tray when I close the window")
        self._tray.setObjectName("closeToTrayCheck")
        self._tray.setChecked(s.close_to_tray)
        for box in (self._auto_start, self._launch, self._tray):
            start.body.addWidget(box)
        root.addWidget(start)

        root.addStretch(1)

        # ── Save (pinned below the scroll area so it never scrolls away) ─────
        bar = QHBoxLayout()
        bar.setContentsMargins(28, 8, 28, 16)
        self._status = QLabel("")
        self._status.setObjectName("statusLabel")
        self._status.setProperty("role", "muted")
        bar.addWidget(self._status, 1)
        save = QPushButton("Save changes")
        save.setObjectName("saveButton")
        save.setProperty("kind", "primary")
        save.clicked.connect(self._save)
        bar.addWidget(save)
        outer.addLayout(bar)

    # ── Behaviour ────────────────────────────────────────────────────────────

    def _show_sensitivity(self) -> None:
        self._sens_value.setText(f"{self._sens.value() / 10:.1f}×")

    def _on_sensitivity(self, value: int) -> None:
        self._show_sensitivity()
        self._c.set_sensitivity(value / 10)

    def _save(self) -> None:
        new = Settings(
            port=self._port.value(),
            sensitivity=self._sens.value() / 10,
            auto_start=self._auto_start.isChecked(),
            close_to_tray=self._tray.isChecked(),
        )
        message = "Saved"
        try:
            self._saver(new)
        except OSError as exc:
            self._status.setText(f"Couldn't save settings: {exc}")
            return
        restart = self._c.apply_settings(new)

        want = self._launch.isChecked()
        if want != bool(self._is_enabled()):
            ok = self._enable() if want else self._disable()
            if not ok:
                self._launch.setChecked(not want)
                message = "Couldn't change Windows startup"
        self._status.setText(message)

        if restart:
            answer = QMessageBox.question(
                self, "Restart server",
                f"Restart the server now to use port {new.port}? "
                "Connected phones will reconnect.",
                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                QMessageBox.StandardButton.Yes,
            )
            if answer == QMessageBox.StandardButton.Yes:
                self._c.stop()
                self._c.start()
