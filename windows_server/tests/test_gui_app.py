"""Tray, close-to-tray, quit path, error surfacing and single instance."""
import uuid

import pytest
from PySide6.QtGui import QAction
from PySide6.QtWidgets import QMessageBox, QSystemTrayIcon

from gui import single_instance
from gui.application import AppShell
from gui.settings_store import Settings
from tests.conftest import start_running


@pytest.fixture
def tray_available(monkeypatch):
    def set_(value: bool):
        monkeypatch.setattr(QSystemTrayIcon, "isSystemTrayAvailable",
                            staticmethod(lambda: value))
    set_(True)
    return set_


@pytest.fixture
def shell_factory(qtbot, make_controller, monkeypatch):
    def build(settings=None, executors=None):
        c = make_controller(settings or Settings(port=0), executors=executors)
        quits = []
        shell = AppShell(c, saver=lambda s: None, quit_fn=lambda: quits.append(1))
        qtbot.addWidget(shell.window)
        messages = []
        monkeypatch.setattr(shell.tray, "showMessage",
                            lambda title, text, *a, **k: messages.append((title, text)))
        shell.quits, shell.messages = quits, messages
        made.append(shell)
        return shell
    made = []
    yield build
    for shell in made:
        shell.laser.dispose()


def action(shell, name) -> QAction:
    a = shell.tray.contextMenu().findChild(QAction, name)
    assert a is not None, name
    return a


def test_close_hides_to_tray_when_enabled(qtbot, shell_factory, tray_available):
    shell = shell_factory(Settings(port=0, close_to_tray=True))
    shell.window.show()
    shell.window.close()
    assert not shell.window.isVisible()
    assert shell.quits == []
    assert shell.controller.state == "stopped"


def test_close_to_tray_notifies_once(qtbot, shell_factory, tray_available):
    shell = shell_factory(Settings(port=0, close_to_tray=True))
    for _ in range(2):
        shell.window.show()
        shell.window.close()
    assert [t for t, _ in shell.messages] == ["Still running"]


def test_close_quits_when_tray_unavailable(qtbot, shell_factory, tray_available):
    tray_available(False)
    shell = shell_factory(Settings(port=0, close_to_tray=True))
    shell.window.show()
    shell.window.close()
    assert shell.quits == [1]


def test_close_quits_when_close_to_tray_off(qtbot, shell_factory, tray_available):
    shell = shell_factory(Settings(port=0, close_to_tray=False))
    shell.window.show()
    shell.window.close()
    assert shell.quits == [1]


def test_quit_stops_controller(qtbot, shell_factory):
    execs = []
    shell = shell_factory(executors=execs)
    start_running(qtbot, shell.controller)
    action(shell, "quitAction").trigger()
    assert shell.controller.state == "stopped"
    assert "release_all" in [n for n, _ in execs[-1].calls]
    assert shell.quits == [1]


def test_toggle_action_text_follows_state(qtbot, shell_factory):
    shell = shell_factory()
    toggle = action(shell, "toggleServerAction")
    assert toggle.text() == "Start server"
    toggle.trigger()
    qtbot.waitUntil(lambda: shell.controller.state == "running", timeout=5000)
    assert toggle.text() == "Stop server"
    assert "Running" in shell.tray.toolTip()
    toggle.trigger()
    assert toggle.text() == "Start server"


def test_open_action_shows_window(qtbot, shell_factory):
    shell = shell_factory()
    assert not shell.window.isVisible()
    action(shell, "openAction").trigger()
    assert shell.window.isVisible()


def test_device_paired_shows_tray_message(qtbot, shell_factory):
    shell = shell_factory()
    shell.controller.device_paired.emit("Pixel")
    assert ("Phone paired", "Pixel can now control this PC") in shell.messages


def test_start_error_shows_dialog_when_visible(qtbot, shell_factory, monkeypatch):
    shown = []
    monkeypatch.setattr(QMessageBox, "critical", lambda *a, **k: shown.append(a))
    shell = shell_factory()
    shell.window.show()
    shell.controller.error.emit("port in use")
    assert shown and "port in use" in shown[0][2]
    assert shell.messages == []


def test_start_error_uses_tray_when_hidden(qtbot, shell_factory, monkeypatch):
    monkeypatch.setattr(QMessageBox, "critical",
                        lambda *a, **k: (_ for _ in ()).throw(AssertionError("dialog")))
    shell = shell_factory()
    shell.controller.error.emit("port in use")
    assert ("Server didn't start", "port in use") in shell.messages


def test_second_instance_notifies_first(qtbot):
    """A second *process* finds the first and asks it to show its window.

    Must be a real second process: in one thread the first instance can't
    accept the pipe connection while the notifier blocks on it.
    """
    import os
    import subprocess
    import sys

    name = f"RT-test-{uuid.uuid4().hex}"
    first = single_instance.acquire(name)
    assert first is not None
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    code = (
        "import sys; sys.path.insert(0, %r);"
        "from PySide6.QtCore import QCoreApplication; a = QCoreApplication([]);"
        "from gui import single_instance as si;"
        "print(si.acquire(%r) is None, si.notify_existing(%r))"
    ) % (here, name, name)
    try:
        with qtbot.waitSignal(first.show_requested, timeout=10000):
            proc = subprocess.Popen([sys.executable, "-c", code],
                                    stdout=subprocess.PIPE, text=True)
            qtbot.waitUntil(lambda: proc.poll() is not None, timeout=10000)
        assert proc.stdout.read().split() == ["True", "True"]
    finally:
        first.close()


def test_laser_signal_drives_overlay(qtbot, shell_factory):
    shell = shell_factory()
    shell.controller.laser_changed.emit(True)
    assert shell.laser.is_on
    shell.quit()
    assert not shell.laser.is_on


def test_laser_overlay_is_owned_by_the_window(qtbot, shell_factory):
    shell = shell_factory()
    assert shell.laser.parent() is shell.window


def test_file_received_shows_tray_message(qtbot, shell_factory):
    shell = shell_factory()
    shell.controller.file_received.emit("photo.jpg", "C:/d/photo.jpg", 2_411_724)
    assert ("File received", "photo.jpg (2.3 MB)") in shell.messages


def test_clicking_the_file_message_reveals_it(qtbot, shell_factory, monkeypatch):
    import gui.application as app_mod
    revealed = []
    monkeypatch.setattr(app_mod, "reveal_in_explorer", revealed.append)
    shell = shell_factory()
    shell.controller.file_received.emit("photo.jpg", "C:/d/photo.jpg", 10)
    shell.tray.messageClicked.emit()
    assert revealed == ["C:/d/photo.jpg"]


def test_clicking_another_message_reveals_nothing(qtbot, shell_factory, monkeypatch):
    import gui.application as app_mod
    revealed = []
    monkeypatch.setattr(app_mod, "reveal_in_explorer", revealed.append)
    shell = shell_factory()
    shell.controller.file_received.emit("photo.jpg", "C:/d/photo.jpg", 10)
    shell.controller.device_paired.emit("Pixel")
    shell.tray.messageClicked.emit()
    assert revealed == []
