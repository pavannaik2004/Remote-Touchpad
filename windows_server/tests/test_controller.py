"""ServerController: server lifecycle and server→GUI signal bridging."""
import json
import re
import socket

import pytest
from websockets.sync.client import connect

from gui.controller import ServerController
from gui.settings_store import Settings
from tests.fakes import FakeBroadcast, FakeClipboard, FakeExecutor, FakeFileReceiver


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


@pytest.fixture
def made():
    return []


@pytest.fixture
def clips():
    return []


@pytest.fixture
def receivers():
    return []


@pytest.fixture
def ctrl(qtbot, tmp_path, made, clips, receivers):
    def factory():
        ex = FakeExecutor()
        made.append(ex)
        return ex

    def clip_factory():
        clip = FakeClipboard()
        clips.append(clip)
        return clip

    def file_factory(**kwargs):
        rx = FakeFileReceiver(**kwargs)
        receivers.append(rx)
        return rx
    c = ServerController(
        Settings(port=0), str(tmp_path / "trusted.json"),
        executor_factory=factory, host="127.0.0.1",
        broadcast_factory=FakeBroadcast, clipboard_factory=clip_factory,
        file_receiver_factory=file_factory,
    )
    yield c
    c.stop()


def start_running(qtbot, c):
    c.start()
    qtbot.waitUntil(lambda: c.state == "running", timeout=5000)


def pair_client(c, device_id="d1", name="Pixel"):
    ws = connect(f"ws://127.0.0.1:{c.port}")
    json.loads(ws.recv(timeout=3))
    ws.send(json.dumps({"type": "pair", "device_id": device_id,
                        "device_name": name, "pin": c.pin}))
    reply = json.loads(ws.recv(timeout=3))
    assert reply["type"] == "auth_ok"
    return ws


def test_start_reaches_running_and_port_is_bound(qtbot, ctrl):
    states = []
    ctrl.state_changed.connect(states.append)
    start_running(qtbot, ctrl)
    assert states == ["starting", "running"]
    assert ctrl.port > 0
    assert FakeBroadcast.instances[-1].running
    assert FakeBroadcast.instances[-1].port == ctrl.port


def test_qr_text_format(qtbot, ctrl):
    start_running(qtbot, ctrl)
    assert re.match(r"^rtp://.+:\d+\?pin=\d{6}&name=.+$", ctrl.qr_text)
    assert f"pin={ctrl.pin}" in ctrl.qr_text
    assert f":{ctrl.port}?" in ctrl.qr_text


def test_start_regenerates_pin_and_emits(qtbot, ctrl):
    with qtbot.waitSignal(ctrl.pin_changed, timeout=2000) as blocker:
        ctrl.start()
    assert blocker.args == [ctrl.pin]


def test_regenerate_pin_emits(qtbot, ctrl):
    with qtbot.waitSignal(ctrl.pin_changed, timeout=2000):
        ctrl.regenerate_pin()


def test_start_port_in_use_goes_to_error(qtbot, tmp_path):
    blocker_sock = socket.socket()
    blocker_sock.bind(("127.0.0.1", 0))
    blocker_sock.listen()
    port = blocker_sock.getsockname()[1]
    try:
        c = ServerController(
            Settings(port=port), str(tmp_path / "t.json"),
            executor_factory=FakeExecutor, host="127.0.0.1",
            broadcast_factory=FakeBroadcast,
        )
        with qtbot.waitSignal(c.error, timeout=5000):
            c.start()
        assert c.state == "error"
        blocker_sock.close()
        start_running(qtbot, c)   # can start again after an error
        c.stop()
    finally:
        blocker_sock.close()


def test_pair_emits_device_paired_and_devices_changed(qtbot, ctrl):
    start_running(qtbot, ctrl)
    with qtbot.waitSignal(ctrl.device_paired, timeout=3000) as blocker:
        ws = pair_client(ctrl)
    assert blocker.args == ["Pixel"]
    qtbot.waitUntil(lambda: ctrl.connected_count() == 1, timeout=3000)
    devs = ctrl.devices()
    assert devs[0].id == "d1" and devs[0].name == "Pixel" and devs[0].connected
    ws.close()
    qtbot.waitUntil(lambda: ctrl.connected_count() == 0, timeout=3000)
    assert ctrl.devices()[0].connected is False


def test_forget_device_disconnects_and_removes(qtbot, ctrl):
    start_running(qtbot, ctrl)
    ws = pair_client(ctrl)
    qtbot.waitUntil(lambda: ctrl.connected_count() == 1, timeout=3000)
    with qtbot.waitSignal(ctrl.devices_changed, timeout=3000):
        ctrl.forget_device("d1")
    with pytest.raises(Exception):
        ws.recv(timeout=3)
    assert ctrl.devices() == []


def test_forget_all_clears_store(qtbot, ctrl):
    start_running(qtbot, ctrl)
    pair_client(ctrl, "d1").close()
    pair_client(ctrl, "d2").close()
    qtbot.waitUntil(lambda: len(ctrl.devices()) == 2, timeout=3000)
    ctrl.forget_all()
    assert ctrl.devices() == []


def test_stop_releases_inputs(qtbot, ctrl, made):
    start_running(qtbot, ctrl)
    ctrl.stop()
    assert ctrl.state == "stopped"
    names = [n for n, _ in made[-1].calls]
    assert names.index("release_all") < names.index("shutdown")
    assert not FakeBroadcast.instances[-1].running


def test_stop_while_starting_does_not_leave_server_listening(qtbot, tmp_path):
    port = free_port()
    c = ServerController(
        Settings(port=port), str(tmp_path / "t.json"),
        executor_factory=FakeExecutor, host="127.0.0.1",
        broadcast_factory=FakeBroadcast,
    )
    c.start()
    c.stop()

    def refused():
        s = socket.socket()
        s.settimeout(0.2)
        try:
            s.connect(("127.0.0.1", port))
            return False
        except OSError:
            return True
        finally:
            s.close()
    qtbot.wait(500)
    qtbot.waitUntil(refused, timeout=3000)
    assert c.state == "stopped"


def test_apply_settings_reports_restart_needed(qtbot, ctrl):
    assert ctrl.apply_settings(Settings(port=6001)) is False   # stopped
    ctrl.apply_settings(Settings(port=0))
    start_running(qtbot, ctrl)
    assert ctrl.apply_settings(Settings(port=0)) is False      # same port
    assert ctrl.apply_settings(Settings(port=6002)) is True


def test_set_sensitivity_live(qtbot, ctrl, made):
    start_running(qtbot, ctrl)
    ctrl.set_sensitivity(2.0)
    assert made[-1].sensitivity == 2.0
    assert ctrl.settings.sensitivity == 2.0


# ── Laser ────────────────────────────────────────────────────────────────────

def test_laser_callback_reaches_gui_thread(qtbot, ctrl, made):
    import threading
    start_running(qtbot, ctrl)
    with qtbot.waitSignal(ctrl.laser_changed, timeout=2000) as sig:
        t = threading.Thread(target=made[-1].on_laser_change, args=(True,))
        t.start()
        t.join()
    assert sig.args == [True]


def test_stale_laser_on_dropped_but_off_forwarded(qtbot, ctrl, made):
    start_running(qtbot, ctrl)
    cb = made[-1].on_laser_change
    ctrl.stop()
    seen = []
    ctrl.laser_changed.connect(seen.append)
    cb(True)     # a late "on" from the stopped server must not show the dot
    cb(False)    # a late "off" is harmless and always forwarded
    qtbot.wait(100)
    assert seen == [False]


def test_stop_emits_laser_off(qtbot, ctrl):
    start_running(qtbot, ctrl)
    with qtbot.waitSignal(ctrl.laser_changed, timeout=2000) as sig:
        ctrl.stop()
    assert sig.args == [False]


def test_stop_shuts_the_clipboard_down(qtbot, ctrl, clips):
    start_running(qtbot, ctrl)
    ctrl.stop()
    assert clips[-1].calls[-1] == ("shutdown", ())


def test_restart_builds_a_fresh_clipboard(qtbot, ctrl, clips):
    start_running(qtbot, ctrl)
    ctrl.stop()
    start_running(qtbot, ctrl)
    assert len(clips) == 2
    assert ("shutdown", ()) in clips[0].calls
    assert ("shutdown", ()) not in clips[1].calls


def test_clipboard_packets_reach_the_controllers_clipboard(qtbot, ctrl, clips):
    start_running(qtbot, ctrl)
    ws = pair_client(ctrl)
    try:
        ws.send(json.dumps({"type": "clipboard_get"}))
        assert json.loads(ws.recv(timeout=3)) == {
            "type": "clipboard", "text": "pc text", "truncated": False}
    finally:
        ws.close()


def test_stop_shuts_the_file_receiver_down(qtbot, ctrl, receivers):
    start_running(qtbot, ctrl)
    ctrl.stop()
    assert receivers[-1].calls[-1] == ("shutdown", ())


def test_file_saved_on_the_worker_reaches_the_gui_signal(qtbot, ctrl, receivers):
    import threading
    start_running(qtbot, ctrl)
    with qtbot.waitSignal(ctrl.file_received, timeout=3000) as sig:
        t = threading.Thread(target=receivers[-1].on_saved,
                             args=("a.jpg", "C:/x/a.jpg", 10, "Pixel"))
        t.start()
        t.join()
    assert sig.args == ["a.jpg", "C:/x/a.jpg", 10]


def test_file_packets_reach_the_controllers_receiver(qtbot, ctrl, receivers):
    start_running(qtbot, ctrl)
    ws = pair_client(ctrl)
    try:
        ws.send(json.dumps({"type": "file_end", "id": "f1"}))
        qtbot.waitUntil(lambda: any(c[0] == "end" for c in receivers[-1].calls),
                        timeout=3000)
    finally:
        ws.close()
