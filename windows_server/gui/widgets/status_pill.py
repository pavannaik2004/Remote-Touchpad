"""Small rounded label showing the server state."""

from __future__ import annotations

from PySide6.QtWidgets import QLabel

from gui.theme import repolish

TEXT = {
    "stopped": "Stopped",
    "starting": "Starting…",
    "running": "Running",
    "error": "Error",
}


class StatusPill(QLabel):
    def __init__(self, parent=None) -> None:
        super().__init__(parent)
        self.setObjectName("statusPill")
        self.set_state("stopped")

    def set_state(self, state: str) -> None:
        self.setText(TEXT.get(state, state.capitalize()))
        self.setProperty("state", state)
        repolish(self)
