"""Paths, settings store, QR pixmap and the Windows-startup command."""
import json

from gui.qr import qr_pixmap
from gui.settings_store import Settings, load_settings, save_settings
from utils.windows_registry import startup_command


def test_settings_defaults_when_missing(tmp_path):
    assert load_settings(str(tmp_path / "nope.json")) == Settings()


def test_settings_bad_json_gives_defaults(tmp_path):
    p = tmp_path / "s.json"
    p.write_text("{oops")
    assert load_settings(str(p)) == Settings()


def test_settings_bad_fields_fall_back_individually(tmp_path):
    p = tmp_path / "s.json"
    p.write_text(json.dumps({"port": "abc", "sensitivity": 9, "auto_start": True}))
    s = load_settings(str(p))
    assert s.port == 5000
    assert s.sensitivity == 3.0
    assert s.auto_start is True
    assert s.close_to_tray is True


def test_settings_port_out_of_range_defaults(tmp_path):
    p = tmp_path / "s.json"
    p.write_text(json.dumps({"port": 80}))
    assert load_settings(str(p)).port == 5000


def test_settings_round_trip(tmp_path):
    p = str(tmp_path / "s.json")
    s = Settings(port=6000, sensitivity=1.5, auto_start=True, close_to_tray=False)
    save_settings(s, p)
    assert load_settings(p) == s


def test_save_preserves_unknown_keys(tmp_path):
    p = tmp_path / "s.json"
    p.write_text(json.dumps({"port": 5000, "extra": 1}))
    save_settings(Settings(port=6000), str(p))
    data = json.loads(p.read_text())
    assert data["extra"] == 1 and data["port"] == 6000


def test_qr_pixmap_is_square(qtbot):
    pm = qr_pixmap("rtp://1.2.3.4:5000?pin=123456&name=PC", 180)
    assert not pm.isNull()
    assert pm.width() == 180 and pm.height() == 180


def test_startup_command_has_minimized_flag():
    cmd = startup_command()
    assert cmd.endswith("--minimized")
    assert cmd.startswith('"')
