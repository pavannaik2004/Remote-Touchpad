"""Theme, main window shell and the Home page."""
from PySide6.QtCore import QSize
from PySide6.QtGui import QGuiApplication, QPalette
from PySide6.QtWidgets import QApplication, QLabel, QListWidget, QPushButton

from gui.main_window import MainWindow
from gui.theme import apply_theme
from tests.conftest import pair_client, start_running


def make_window(qtbot, ctrl):
    w = MainWindow(ctrl, settings_saver=lambda s: None)
    qtbot.addWidget(w)
    w.show()
    return w


def find(w, cls, name):
    obj = w.findChild(cls, name)
    assert obj is not None, name
    return obj


def test_home_shows_pin_grouped(qtbot, make_controller):
    c = make_controller()
    w = make_window(qtbot, c)
    pin_label = find(w, QLabel, "pinLabel")
    assert pin_label.text() == f"{c.pin[:3]} {c.pin[3:]}"
    c.regenerate_pin()
    qtbot.waitUntil(lambda: pin_label.text() == f"{c.pin[:3]} {c.pin[3:]}")


def test_home_qr_hidden_until_running(qtbot, make_controller):
    c = make_controller()
    w = make_window(qtbot, c)
    qr = find(w, QLabel, "qrLabel")
    assert not qr.isVisible()
    start_running(qtbot, c)
    qtbot.waitUntil(qr.isVisible)


def test_start_stop_button_drives_controller(qtbot, make_controller):
    c = make_controller()
    w = make_window(qtbot, c)
    btn = find(w, QPushButton, "startStopButton")
    assert btn.text() == "Start server"
    btn.click()
    qtbot.waitUntil(lambda: c.state == "running", timeout=5000)
    assert btn.text() == "Stop server"
    btn.click()
    assert c.state == "stopped"
    assert btn.text() == "Start server"


def test_copy_button_sets_clipboard(qtbot, make_controller):
    c = make_controller()
    w = make_window(qtbot, c)
    find(w, QPushButton, "copyButton").click()
    assert QGuiApplication.clipboard().text() == f"{c.local_ip}:{c.port}"


def test_footer_counts_connected_phones(qtbot, make_controller):
    c = make_controller()
    w = make_window(qtbot, c)
    footer = find(w, QLabel, "footerLabel")
    assert "stopped" in footer.text().lower()
    start_running(qtbot, c)
    ws = pair_client(c)
    qtbot.waitUntil(lambda: "1 phone connected" in footer.text(), timeout=3000)
    ws.close()


def test_window_has_four_pages_in_order(qtbot, make_controller):
    w = make_window(qtbot, make_controller())
    sidebar = find(w, QListWidget, "sidebar")
    assert [sidebar.item(i).text() for i in range(sidebar.count())] == [
        "Home", "Devices", "Settings", "Logs"]
    assert w.minimumSize() == QSize(720, 480)
    w.show_page("Settings")
    assert sidebar.currentRow() == 2


def test_apply_theme_returns_scheme(qtbot):
    app = QApplication.instance()
    scheme = apply_theme(app)
    assert scheme in {"dark", "light"}
    expected = "#d0bcff" if scheme == "dark" else "#6750a4"
    assert app.palette().color(QPalette.ColorRole.Highlight).name() == expected


def test_pin_not_dimmed_while_running(qtbot, make_controller):
    """Card children must be re-styled when the card's dimmed flag flips."""
    from gui import theme
    c = make_controller()
    w = make_window(qtbot, c)
    apply_theme(QApplication.instance())
    pin = find(w, QLabel, "pinLabel")
    start_running(qtbot, c)
    qtbot.wait(50)
    assert pin.palette().color(pin.foregroundRole()).name() == theme.colors()["accent"].lower()
