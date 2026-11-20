"""Settings page: fields, save, live sensitivity, startup toggle, restart offer."""
import socket

from PySide6.QtWidgets import QCheckBox, QLabel, QMessageBox, QPushButton, QSlider, QSpinBox

from gui.pages.settings import SettingsPage
from gui.settings_store import Settings
from tests.conftest import start_running


class FakeStartup:
    def __init__(self, enabled=False, ok=True):
        self.enabled, self.ok, self.calls = enabled, ok, []

    def is_enabled(self):
        return self.enabled

    def enable(self):
        self.calls.append("enable")
        if self.ok:
            self.enabled = True
        return self.ok

    def disable(self):
        self.calls.append("disable")
        if self.ok:
            self.enabled = False
        return self.ok

    def triple(self):
        return (self.is_enabled, self.enable, self.disable)


def make_page(qtbot, c, saved=None, startup=None):
    saved = saved if saved is not None else []
    startup = startup or FakeStartup()
    p = SettingsPage(c, saved.append, startup=startup.triple())
    qtbot.addWidget(p)
    p.show()
    return p


def f(p, cls, name):
    w = p.findChild(cls, name)
    assert w is not None, name
    return w


def test_fields_load_from_settings(qtbot, make_controller):
    c = make_controller(Settings(port=6000, sensitivity=1.5, auto_start=True,
                                 close_to_tray=False))
    p = make_page(qtbot, c, startup=FakeStartup(enabled=True))
    assert f(p, QSpinBox, "portSpin").value() == 6000
    assert f(p, QSlider, "sensitivitySlider").value() == 15
    assert f(p, QLabel, "sensitivityValue").text() == "1.5×"
    assert f(p, QCheckBox, "autoStartCheck").isChecked()
    assert not f(p, QCheckBox, "closeToTrayCheck").isChecked()
    assert f(p, QCheckBox, "launchWithWindowsCheck").isChecked()


def test_save_calls_saver_with_values(qtbot, make_controller):
    saved = []
    c = make_controller(Settings(port=6000))
    p = make_page(qtbot, c, saved)
    f(p, QSpinBox, "portSpin").setValue(6100)
    f(p, QCheckBox, "autoStartCheck").setChecked(True)
    f(p, QCheckBox, "closeToTrayCheck").setChecked(False)
    f(p, QPushButton, "saveButton").click()
    assert saved == [Settings(port=6100, sensitivity=1.0, auto_start=True,
                              close_to_tray=False)]
    assert c.settings.port == 6100
    assert f(p, QLabel, "statusLabel").text() == "Saved"


def test_sensitivity_applies_live(qtbot, make_controller):
    execs = []
    c = make_controller(Settings(port=0), executors=execs)
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    f(p, QSlider, "sensitivitySlider").setValue(22)
    assert execs[-1].sensitivity == 2.2
    assert f(p, QLabel, "sensitivityValue").text() == "2.2×"


def test_startup_toggle_failure_reverts_checkbox(qtbot, make_controller):
    startup = FakeStartup(enabled=False, ok=False)
    c = make_controller(Settings(port=6000))
    p = make_page(qtbot, c, startup=startup)
    box = f(p, QCheckBox, "launchWithWindowsCheck")
    box.setChecked(True)
    f(p, QPushButton, "saveButton").click()
    assert startup.calls == ["enable"]
    assert not box.isChecked()
    assert f(p, QLabel, "statusLabel").text() == "Couldn't change Windows startup"


def test_startup_toggle_success(qtbot, make_controller):
    startup = FakeStartup(enabled=False)
    p = make_page(qtbot, make_controller(Settings(port=6000)), startup=startup)
    f(p, QCheckBox, "launchWithWindowsCheck").setChecked(True)
    f(p, QPushButton, "saveButton").click()
    assert startup.enabled is True


def test_port_change_while_running_offers_restart(qtbot, make_controller, monkeypatch):
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    new_port = s.getsockname()[1]
    s.close()
    c = make_controller(Settings(port=0))
    p = make_page(qtbot, c)
    start_running(qtbot, c)
    asked = []

    def yes(*a, **k):
        asked.append(a)
        return QMessageBox.StandardButton.Yes
    monkeypatch.setattr(QMessageBox, "question", yes)
    f(p, QSpinBox, "portSpin").setValue(new_port)
    f(p, QPushButton, "saveButton").click()
    assert asked
    qtbot.waitUntil(lambda: c.state == "running" and c.port == new_port, timeout=5000)


def test_no_restart_offer_when_stopped(qtbot, make_controller, monkeypatch):
    c = make_controller(Settings(port=6000))
    p = make_page(qtbot, c)
    monkeypatch.setattr(QMessageBox, "question",
                        lambda *a, **k: (_ for _ in ()).throw(AssertionError("asked")))
    f(p, QSpinBox, "portSpin").setValue(6200)
    f(p, QPushButton, "saveButton").click()
    assert c.state == "stopped"


def test_port_field_is_wide_enough_to_show_text(qtbot, make_controller):
    """With the app stylesheet, removing the spin arrows via NoButtons made the
    inner line edit 1 px wide, so the port was invisible."""
    from PySide6.QtWidgets import QApplication
    from gui.theme import apply_theme
    apply_theme(QApplication.instance())
    p = make_page(qtbot, make_controller(Settings(port=6000)))
    qtbot.wait(10)
    assert f(p, QSpinBox, "portSpin").lineEdit().width() > 60
