"""Logs page and the thread-safe logging bridge."""
import logging
import threading

import pytest
from PySide6.QtWidgets import QComboBox, QPlainTextEdit, QPushButton

from gui.log_bridge import install_log_bridge
from gui.pages.logs import LogsPage
from utils.logger import get_logger


@pytest.fixture
def handler():
    h = install_log_bridge()
    yield h
    logging.getLogger().removeHandler(h)


def make_page(qtbot, handler):
    p = LogsPage(handler)
    qtbot.addWidget(p)
    p.show()
    return p


def view(p) -> QPlainTextEdit:
    return p.findChild(QPlainTextEdit, "logView")


def test_records_from_worker_thread_reach_view(qtbot, handler):
    p = make_page(qtbot, handler)
    t = threading.Thread(target=lambda: get_logger("Worker").info("hello from thread"))
    t.start()
    t.join()
    qtbot.waitUntil(lambda: "hello from thread" in view(p).toPlainText(), timeout=3000)
    assert "Worker" in view(p).toPlainText()


def test_level_filter_hides_debug(qtbot, handler):
    p = make_page(qtbot, handler)
    log = get_logger("Filter")
    log.debug("quiet detail")
    log.info("normal line")
    qtbot.waitUntil(lambda: "normal line" in view(p).toPlainText(), timeout=3000)
    assert "quiet detail" not in view(p).toPlainText()       # default: Info
    p.findChild(QComboBox, "levelCombo").setCurrentText("Debug")
    assert "quiet detail" in view(p).toPlainText()            # re-rendered from buffer
    p.findChild(QComboBox, "levelCombo").setCurrentText("Error")
    assert "normal line" not in view(p).toPlainText()


def test_view_capped_at_2000_lines(qtbot, handler):
    p = make_page(qtbot, handler)
    log = get_logger("Flood")
    for i in range(2100):
        log.info("line %d", i)
    qtbot.waitUntil(lambda: "line 2099" in view(p).toPlainText(), timeout=5000)
    assert view(p).blockCount() <= 2000


def test_clear_empties_view(qtbot, handler):
    p = make_page(qtbot, handler)
    get_logger("Clear").info("something")
    qtbot.waitUntil(lambda: "something" in view(p).toPlainText(), timeout=3000)
    p.findChild(QPushButton, "clearButton").click()
    assert view(p).toPlainText() == ""
    p.findChild(QComboBox, "levelCombo").setCurrentText("Debug")
    assert "something" not in view(p).toPlainText()           # buffer cleared too


def test_copy_all(qtbot, handler):
    from PySide6.QtGui import QGuiApplication
    p = make_page(qtbot, handler)
    get_logger("Copy").info("copy me")
    qtbot.waitUntil(lambda: "copy me" in view(p).toPlainText(), timeout=3000)
    p.findChild(QPushButton, "copyLogsButton").click()
    assert "copy me" in QGuiApplication.clipboard().text()


def test_get_logger_no_duplicate_stdout_lines(capsys):
    get_logger("Dup").info("exactly once please")
    out = capsys.readouterr().out
    assert out.count("exactly once please") == 1
