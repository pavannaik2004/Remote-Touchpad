"""Logs: what the server has been doing, out of the way until needed."""

from __future__ import annotations

import html
import logging
from collections import deque

from PySide6.QtGui import QGuiApplication
from PySide6.QtWidgets import (
    QComboBox, QHBoxLayout, QLabel, QPlainTextEdit, QPushButton, QVBoxLayout,
    QWidget,
)

from gui.theme import colors

MAX_LINES = 2000
LEVELS = {"Debug": logging.DEBUG, "Info": logging.INFO,
          "Warning": logging.WARNING, "Error": logging.ERROR}


def _colour(levelno: int) -> str:
    c = colors()
    if levelno >= logging.ERROR:
        return c["err"]
    if levelno >= logging.WARNING:
        return c["warn"]
    if levelno <= logging.DEBUG:
        return c["muted"]
    return c["text"]


class LogsPage(QWidget):
    def __init__(self, handler, parent=None) -> None:
        super().__init__(parent)
        self._buffer: deque[tuple[int, str]] = deque(maxlen=MAX_LINES)

        root = QVBoxLayout(self)
        root.setContentsMargins(28, 24, 28, 20)
        root.setSpacing(12)

        header = QHBoxLayout()
        title = QLabel("Logs")
        title.setObjectName("pageTitle")
        header.addWidget(title, 1)
        header.addWidget(QLabel("Show"))
        self._level = QComboBox()
        self._level.setObjectName("levelCombo")
        self._level.addItems(list(LEVELS))
        self._level.setCurrentText("Info")
        self._level.currentTextChanged.connect(lambda _t: self._rerender())
        header.addWidget(self._level)
        copy = QPushButton("Copy all")
        copy.setObjectName("copyLogsButton")
        copy.clicked.connect(
            lambda: QGuiApplication.clipboard().setText(self._view.toPlainText()))
        header.addWidget(copy)
        clear = QPushButton("Clear")
        clear.setObjectName("clearButton")
        clear.clicked.connect(self._clear)
        header.addWidget(clear)
        root.addLayout(header)

        self._view = QPlainTextEdit()
        self._view.setObjectName("logView")
        self._view.setReadOnly(True)
        self._view.setMaximumBlockCount(MAX_LINES)
        self._view.setLineWrapMode(QPlainTextEdit.LineWrapMode.NoWrap)
        root.addWidget(self._view, 1)

        handler.emitter.record.connect(self._on_record)

    def _min_level(self) -> int:
        return LEVELS.get(self._level.currentText(), logging.INFO)

    def _append(self, levelno: int, text: str) -> None:
        self._view.appendHtml(
            f'<span style="color:{_colour(levelno)}; white-space:pre">'
            f"{html.escape(text)}</span>")

    def _on_record(self, levelno: int, text: str) -> None:
        self._buffer.append((levelno, text))
        if levelno < self._min_level():
            return
        bar = self._view.verticalScrollBar()
        at_bottom = bar.value() >= bar.maximum() - 2
        keep = bar.value()
        self._append(levelno, text)
        # Follow new lines only if the reader was already at the bottom.
        bar.setValue(bar.maximum() if at_bottom else keep)

    def _rerender(self) -> None:
        self._view.clear()
        floor = self._min_level()
        for levelno, text in self._buffer:
            if levelno >= floor:
                self._append(levelno, text)
        bar = self._view.verticalScrollBar()
        bar.setValue(bar.maximum())

    def _clear(self) -> None:
        self._buffer.clear()
        self._view.clear()
