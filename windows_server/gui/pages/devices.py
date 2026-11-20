"""Devices: phones paired with this PC, with disconnect and forget."""

from __future__ import annotations

from datetime import datetime
from typing import Optional

from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (
    QFrame, QHBoxLayout, QLabel, QMessageBox, QPushButton, QScrollArea,
    QVBoxLayout, QWidget,
)


EMPTY_TEXT = "No phones paired yet — scan the QR on Home."


def relative_time(iso: str, now: Optional[datetime] = None) -> str:
    """'just now' / 'N min ago' / 'N h ago' / 'N d ago', or 'unknown'."""
    try:
        then = datetime.fromisoformat(iso)
    except (TypeError, ValueError):
        return "unknown"
    secs = max(0, int(((now or datetime.now()) - then).total_seconds()))
    if secs < 60:
        return "just now"
    if secs < 3600:
        return f"{secs // 60} min ago"
    if secs < 86400:
        return f"{secs // 3600} h ago"
    return f"{secs // 86400} d ago"


def _paired_on(iso: str) -> str:
    try:
        return "Paired " + datetime.fromisoformat(iso).strftime("%d %b %Y").lstrip("0")
    except (TypeError, ValueError):
        return ""


def _confirm(parent: QWidget, title: str, text: str) -> bool:
    answer = QMessageBox.question(
        parent, title, text,
        QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
        QMessageBox.StandardButton.No,
    )
    return answer == QMessageBox.StandardButton.Yes


class DevicesPage(QWidget):
    def __init__(self, controller, parent=None) -> None:
        super().__init__(parent)
        self._c = controller

        root = QVBoxLayout(self)
        root.setContentsMargins(28, 24, 28, 20)
        root.setSpacing(16)

        header = QHBoxLayout()
        col = QVBoxLayout()
        col.setSpacing(4)
        title = QLabel("Devices")
        title.setObjectName("pageTitle")
        col.addWidget(title)
        sub = QLabel("Phones that have paired with this PC. "
                     "A forgotten phone has to enter the PIN again.")
        sub.setProperty("role", "muted")
        sub.setWordWrap(True)
        col.addWidget(sub)
        header.addLayout(col, 1)
        self._forget_all = QPushButton("Forget all")
        self._forget_all.setObjectName("forgetAllButton")
        self._forget_all.setProperty("kind", "danger")
        self._forget_all.clicked.connect(self._on_forget_all)
        header.addWidget(self._forget_all, 0, Qt.AlignmentFlag.AlignTop)
        root.addLayout(header)

        self._empty = QLabel(EMPTY_TEXT)
        self._empty.setObjectName("emptyLabel")
        self._empty.setProperty("role", "muted")
        root.addWidget(self._empty)

        self._list = QWidget()
        self._list_layout = QVBoxLayout(self._list)
        self._list_layout.setContentsMargins(0, 0, 0, 0)
        self._list_layout.setSpacing(8)
        self._list_layout.addStretch(1)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setWidget(self._list)
        root.addWidget(scroll, 1)

        controller.devices_changed.connect(self.refresh)
        controller.state_changed.connect(lambda _s: self.refresh())
        # "Last seen 5 min ago" goes stale on its own; re-render each minute.
        self._tick = QTimer(self)
        self._tick.setInterval(60_000)
        self._tick.timeout.connect(self.refresh)
        self._tick.start()
        self.refresh()

    def refresh(self) -> None:
        while self._list_layout.count() > 1:            # keep the trailing stretch
            item = self._list_layout.takeAt(0)
            w = item.widget()
            if w is not None:
                w.setParent(None)                        # gone from findChild now
                w.deleteLater()
        devices = self._c.devices()
        for i, dev in enumerate(devices):
            self._list_layout.insertWidget(i, self._row(dev))
        self._empty.setVisible(not devices)
        self._forget_all.setEnabled(bool(devices))

    def _row(self, dev) -> QWidget:
        row = QFrame()
        row.setObjectName(f"deviceRow-{dev.id}")
        row.setProperty("role", "deviceRow")   # styled by theme.py, so it follows light/dark
        h = QHBoxLayout(row)
        h.setContentsMargins(16, 12, 12, 12)
        h.setSpacing(12)

        dot = QLabel("●")
        dot.setObjectName("deviceDot")
        dot.setProperty("connected", dev.connected)
        h.addWidget(dot, 0, Qt.AlignmentFlag.AlignTop)

        text = QVBoxLayout()
        text.setSpacing(2)
        name = QLabel(dev.name)
        name.setObjectName("nameLabel")
        name.setStyleSheet("font-weight: 600;")
        text.addWidget(name)
        state = QLabel("Connected" if dev.connected
                       else f"Last seen {relative_time(dev.last_seen)}")
        state.setObjectName("stateLabel")
        state.setProperty("role", "muted")
        text.addWidget(state)
        paired = _paired_on(dev.paired_at)
        if paired:
            p = QLabel(paired)
            p.setObjectName("pairedLabel")
            p.setProperty("role", "muted")
            text.addWidget(p)
        h.addLayout(text, 1)

        if dev.connected:
            disc = QPushButton("Disconnect")
            disc.setObjectName("disconnectButton")
            disc.clicked.connect(lambda _=False, i=dev.id: self._c.disconnect_device(i))
            h.addWidget(disc, 0, Qt.AlignmentFlag.AlignVCenter)
        forget = QPushButton("Forget")
        forget.setObjectName("forgetButton")
        forget.setProperty("kind", "danger")
        forget.clicked.connect(lambda _=False, d=dev: self._on_forget(d))
        h.addWidget(forget, 0, Qt.AlignmentFlag.AlignVCenter)
        return row

    def _on_forget(self, dev) -> None:
        if _confirm(self, "Forget phone",
                    f"Forget {dev.name}? It will need the PIN to connect again."):
            self._c.forget_device(dev.id)

    def _on_forget_all(self) -> None:
        if _confirm(self, "Forget all phones",
                    "Forget every paired phone? Each one will need the PIN to "
                    "connect again."):
            self._c.forget_all()
