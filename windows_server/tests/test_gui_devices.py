"""Devices page: list of paired phones with disconnect / forget."""
from datetime import datetime, timedelta

from PySide6.QtWidgets import QLabel, QMessageBox, QPushButton, QWidget

from gui.pages.devices import EMPTY_TEXT, DevicesPage, relative_time
from tests.conftest import pair_client, start_running

NOW = datetime(2026, 11, 20, 12, 0, 0)


def ago(**kw) -> str:
    return (NOW - timedelta(**kw)).isoformat(timespec="seconds")


def test_relative_time_buckets():
    assert relative_time(ago(seconds=30), NOW) == "just now"
    assert relative_time(ago(minutes=5), NOW) == "5 min ago"
    assert relative_time(ago(hours=3), NOW) == "3 h ago"
    assert relative_time(ago(days=2), NOW) == "2 d ago"
    assert relative_time("garbage", NOW) == "unknown"
    assert relative_time("", NOW) == "unknown"


def make_page(qtbot, c):
    p = DevicesPage(c)
    qtbot.addWidget(p)
    p.show()
    return p


def row(page, dev_id):
    return page.findChild(QWidget, f"deviceRow-{dev_id}")


def test_empty_state_copy(qtbot, make_controller):
    p = make_page(qtbot, make_controller())
    empty = p.findChild(QLabel, "emptyLabel")
    assert empty.isVisible()
    assert empty.text() == EMPTY_TEXT == "No phones paired yet — scan the QR on Home."
    assert not p.findChild(QPushButton, "forgetAllButton").isEnabled()


def test_paired_device_row_appears_connected(qtbot, make_controller):
    c = make_controller()
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    ws = pair_client(c, "d1", "Pixel 7")
    qtbot.waitUntil(lambda: row(p, "d1") is not None, timeout=3000)
    qtbot.waitUntil(lambda: row(p, "d1").findChild(QLabel, "stateLabel").text() == "Connected",
                    timeout=3000)
    assert row(p, "d1").findChild(QLabel, "nameLabel").text() == "Pixel 7"
    assert not p.findChild(QLabel, "emptyLabel").isVisible()
    ws.close()


def test_forget_requires_confirmation(qtbot, make_controller, monkeypatch):
    c = make_controller()
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    pair_client(c, "d1").close()
    qtbot.waitUntil(lambda: row(p, "d1") is not None, timeout=3000)

    monkeypatch.setattr(QMessageBox, "question",
                        lambda *a, **k: QMessageBox.StandardButton.No)
    row(p, "d1").findChild(QPushButton, "forgetButton").click()
    assert [d.id for d in c.devices()] == ["d1"]

    monkeypatch.setattr(QMessageBox, "question",
                        lambda *a, **k: QMessageBox.StandardButton.Yes)
    row(p, "d1").findChild(QPushButton, "forgetButton").click()
    qtbot.waitUntil(lambda: row(p, "d1") is None, timeout=3000)
    assert c.devices() == []


def test_forget_all_requires_confirmation(qtbot, make_controller, monkeypatch):
    c = make_controller()
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    pair_client(c, "d1").close()
    pair_client(c, "d2").close()
    qtbot.waitUntil(lambda: row(p, "d1") is not None and row(p, "d2") is not None,
                    timeout=3000)
    monkeypatch.setattr(QMessageBox, "question",
                        lambda *a, **k: QMessageBox.StandardButton.Yes)
    p.findChild(QPushButton, "forgetAllButton").click()
    assert c.devices() == []
    qtbot.waitUntil(lambda: p.findChild(QLabel, "emptyLabel").isVisible(), timeout=3000)


def test_disconnect_button_only_when_connected(qtbot, make_controller):
    c = make_controller()
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    ws = pair_client(c, "d1")
    qtbot.waitUntil(lambda: c.connected_count() == 1, timeout=3000)
    qtbot.waitUntil(
        lambda: row(p, "d1") is not None
        and row(p, "d1").findChild(QPushButton, "disconnectButton") is not None,
        timeout=3000)
    row(p, "d1").findChild(QPushButton, "disconnectButton").click()
    qtbot.waitUntil(lambda: c.connected_count() == 0, timeout=3000)
    qtbot.waitUntil(
        lambda: row(p, "d1").findChild(QPushButton, "disconnectButton") is None,
        timeout=3000)
    ws.close()


def test_rows_carry_no_baked_colours(qtbot, make_controller):
    """Row colours must come from the app stylesheet so a Windows light/dark
    switch restyles them; an inline stylesheet freezes the old theme."""
    c = make_controller()
    c._store.add("d1", "Pixel")
    p = make_page(qtbot, c)
    r = row(p, "d1")
    for w in [r, *r.findChildren(QWidget)]:
        assert "#" not in w.styleSheet(), w.objectName()
