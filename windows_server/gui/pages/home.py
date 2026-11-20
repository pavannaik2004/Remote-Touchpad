"""Home: is it running, and how does a phone connect?"""

from __future__ import annotations

from PySide6.QtCore import Qt, Signal
from PySide6.QtGui import QGuiApplication
from PySide6.QtWidgets import (
    QHBoxLayout, QLabel, QPushButton, QSizePolicy, QVBoxLayout, QWidget,
)

from gui.qr import qr_pixmap
from gui.theme import repolish
from gui.widgets.card import Card
from gui.widgets.status_pill import StatusPill

QR_SIZE = 160


def _muted(text: str) -> QLabel:
    lbl = QLabel(text)
    lbl.setProperty("role", "muted")
    lbl.setWordWrap(True)
    return lbl


class HomePage(QWidget):
    open_devices = Signal()

    def __init__(self, controller, parent=None) -> None:
        super().__init__(parent)
        self._c = controller
        self._last_error = ""

        root = QVBoxLayout(self)
        root.setContentsMargins(28, 24, 28, 20)
        root.setSpacing(18)

        # ── Header ───────────────────────────────────────────────────────────
        header = QHBoxLayout()
        title_col = QVBoxLayout()
        title_col.setSpacing(4)
        title = QLabel("Connect a phone")
        title.setObjectName("pageTitle")
        title_col.addWidget(title)
        title_col.addWidget(_muted(
            "Open Remote Touchpad on your phone and scan the code, "
            "or type the address and PIN."))
        header.addLayout(title_col, 1)

        self._pill = StatusPill()
        header.addWidget(self._pill, 0, Qt.AlignmentFlag.AlignTop)
        self._start_stop = QPushButton("Start server")
        self._start_stop.setObjectName("startStopButton")
        self._start_stop.setProperty("kind", "primary")
        self._start_stop.setCursor(Qt.CursorShape.PointingHandCursor)
        self._start_stop.clicked.connect(self._toggle)
        header.addWidget(self._start_stop, 0, Qt.AlignmentFlag.AlignTop)
        root.addLayout(header)

        # ── Connect card ─────────────────────────────────────────────────────
        self._card = Card(margins=20)
        row = QHBoxLayout()
        row.setSpacing(24)

        self._qr_frame = QWidget()
        self._qr_frame.setObjectName("qrFrame")
        qr_box = QVBoxLayout(self._qr_frame)
        qr_box.setContentsMargins(10, 10, 10, 10)
        self._qr = QLabel()
        self._qr.setObjectName("qrLabel")
        self._qr.setFixedSize(QR_SIZE, QR_SIZE)
        qr_box.addWidget(self._qr)
        row.addWidget(self._qr_frame, 0, Qt.AlignmentFlag.AlignTop)

        self._qr_placeholder = QLabel("Start the server\nto show the code")
        self._qr_placeholder.setObjectName("qrPlaceholder")
        self._qr_placeholder.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._qr_placeholder.setFixedSize(QR_SIZE + 20, QR_SIZE + 20)
        row.addWidget(self._qr_placeholder, 0, Qt.AlignmentFlag.AlignTop)

        info = QVBoxLayout()
        info.setSpacing(4)
        info.addWidget(_muted("Pairing PIN"))
        pin_row = QHBoxLayout()
        self._pin = QLabel()
        self._pin.setObjectName("pinLabel")
        self._pin.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        # Never let the layout squeeze the PIN or address into clipping.
        self._pin.setSizePolicy(QSizePolicy.Policy.Minimum, QSizePolicy.Policy.Preferred)
        pin_row.addWidget(self._pin)
        pin_row.addStretch(1)
        info.addLayout(pin_row)
        new_pin = QPushButton("New PIN")
        new_pin.setObjectName("newPinButton")
        new_pin.setProperty("kind", "link")
        new_pin.setCursor(Qt.CursorShape.PointingHandCursor)
        new_pin.setToolTip("Phones that are already paired keep working.")
        new_pin.clicked.connect(self._c.regenerate_pin)
        info.addWidget(new_pin, 0, Qt.AlignmentFlag.AlignLeft)

        info.addSpacing(18)
        info.addWidget(_muted("Address"))
        self._address = QLabel()
        self._address.setObjectName("addressLabel")
        self._address.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self._address.setSizePolicy(QSizePolicy.Policy.Minimum, QSizePolicy.Policy.Preferred)
        info.addWidget(self._address)
        copy = QPushButton("Copy address")
        copy.setObjectName("copyButton")
        copy.setProperty("kind", "link")
        copy.setCursor(Qt.CursorShape.PointingHandCursor)
        copy.clicked.connect(self._copy_address)
        info.addWidget(copy, 0, Qt.AlignmentFlag.AlignLeft)
        info.addStretch(1)
        row.addLayout(info, 1)

        self._card.body.addLayout(row)
        root.addWidget(self._card)

        # ── Footer ───────────────────────────────────────────────────────────
        self._footer = QLabel()
        self._footer.setObjectName("footerLabel")
        self._footer.setProperty("role", "muted")
        self._footer.setWordWrap(True)
        self._footer.setTextFormat(Qt.TextFormat.RichText)
        self._footer.linkActivated.connect(lambda _href: self.open_devices.emit())
        root.addWidget(self._footer)
        root.addStretch(1)

        controller.state_changed.connect(self._refresh)
        controller.pin_changed.connect(lambda _p: self._refresh())
        controller.devices_changed.connect(self._refresh)
        controller.error.connect(self._on_error)
        self._refresh()

    # ── Behaviour ────────────────────────────────────────────────────────────

    def _toggle(self) -> None:
        if self._c.state in ("running", "starting"):
            self._c.stop()
        else:
            self._last_error = ""
            self._c.start()

    def _copy_address(self) -> None:
        QGuiApplication.clipboard().setText(f"{self._c.local_ip}:{self._c.port}")

    def _on_error(self, message: str) -> None:
        self._last_error = message
        self._refresh()

    def _refresh(self, *_args) -> None:
        c = self._c
        state = c.state
        running = state == "running"

        self._pill.set_state(state)
        self._start_stop.setText("Stop server" if state in ("running", "starting")
                                 else "Start server")
        self._start_stop.setEnabled(state != "starting")

        pin = c.pin
        self._pin.setText(f"{pin[:3]} {pin[3:]}")
        self._address.setText(f"{c.local_ip} : {c.port}")

        self._qr_frame.setVisible(running)
        self._qr_placeholder.setVisible(not running)
        if running:
            self._qr.setPixmap(qr_pixmap(c.qr_text, QR_SIZE))
        self._card.setProperty("dimmed", not running)
        repolish(self._card, recursive=True)

        self._footer.setText(self._footer_text(state))

    def _footer_text(self, state: str) -> str:
        if state == "running":
            n = self._c.connected_count()
            phones = ("No phones connected" if n == 0
                      else f"{n} phone{'s' if n != 1 else ''} connected")
            return f'Visible on your network. <a href="devices">{phones}</a>.'
        if state == "starting":
            return "Starting the server…"
        if state == "error":
            msg = self._last_error or "unknown error"
            return f"Couldn't start the server: {msg}"
        return "The server is stopped. Phones can't connect until you start it."
