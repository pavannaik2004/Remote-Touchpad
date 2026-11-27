"""Test-wide setup: GUI tests run headless."""
import os

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

import gc  # noqa: E402
import json  # noqa: E402

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _collect_garbage_on_the_main_thread():
    """Free each test's cyclic garbage here, on the GUI thread.

    Controllers and tray menus end up in reference cycles. Left to the
    cyclic GC, they are freed by whichever thread next trips a collection,
    often a later test's ServerThread, and destroying Qt objects there
    intermittently deadlocks the suite (seen inside Thread.start(), with the
    new thread stuck in a GC triggered by asyncio.new_event_loop()).
    """
    yield
    gc.collect()


@pytest.fixture
def make_controller(qtbot, tmp_path):
    """Build ServerControllers wired to fakes; all are stopped at teardown."""
    from gui.controller import ServerController
    from gui.settings_store import Settings
    from tests.fakes import (FakeBroadcast, FakeClipboard, FakeExecutor,
                             FakeFileReceiver)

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
            file_receiver_factory=FakeFileReceiver,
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
