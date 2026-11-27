"""Test-wide setup: GUI tests run headless."""
import os

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

import json  # noqa: E402

import pytest  # noqa: E402


@pytest.fixture
def make_controller(qtbot, tmp_path):
    """Build ServerControllers wired to fakes; all are stopped at teardown."""
    from gui.controller import ServerController
    from gui.settings_store import Settings
    from tests.fakes import FakeBroadcast, FakeClipboard, FakeExecutor

    made = []

    def factory(settings=None, executors=None):
        def exec_factory():
            ex = FakeExecutor()
            if executors is not None:
                executors.append(ex)
            return ex
        c = ServerController(
            settings or Settings(port=0), str(tmp_path / f"trusted{len(made)}.json"),
            executor_factory=exec_factory, host="127.0.0.1",
            broadcast_factory=FakeBroadcast, clipboard_factory=FakeClipboard,
        )
        made.append(c)
        return c

    yield factory
    for c in made:
        c.stop()


def start_running(qtbot, c):
    c.start()
    qtbot.waitUntil(lambda: c.state == "running", timeout=5000)


def pair_client(c, device_id="d1", name="Pixel"):
    from websockets.sync.client import connect
    ws = connect(f"ws://127.0.0.1:{c.port}")
    json.loads(ws.recv(timeout=3))
    ws.send(json.dumps({"type": "pair", "device_id": device_id,
                        "device_name": name, "pin": c.pin}))
    assert json.loads(ws.recv(timeout=3))["type"] == "auth_ok"
    return ws
