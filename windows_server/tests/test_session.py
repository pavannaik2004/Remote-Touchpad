"""Tests for server.session.Session — thread-safe send/close onto an asyncio loop."""
import asyncio
import json
import threading
import time

import pytest
from websockets.exceptions import ConnectionClosedOK

from server.session import Session


class FakeWs:
    def __init__(self, fail_with=None):
        self.sent = []
        self.closed = False
        self._fail_with = fail_with

    async def send(self, text):
        if self._fail_with is not None:
            raise self._fail_with
        self.sent.append(text)

    async def close(self, code=1000, reason=""):
        self.closed = True


@pytest.fixture
def loop():
    lp = asyncio.new_event_loop()
    t = threading.Thread(target=lp.run_forever, daemon=True)
    t.start()
    yield lp
    lp.call_soon_threadsafe(lp.stop)
    t.join(timeout=2)
    lp.close()


def _wait_for(cond, timeout=2.0):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.01)
    return False


def test_send_from_other_thread_delivers_json(loop):
    ws = FakeWs()
    s = Session(ws, loop, ("1.2.3.4", 5555))
    s.send({"type": "x", "n": 1})
    assert _wait_for(lambda: ws.sent)
    assert json.loads(ws.sent[0]) == {"type": "x", "n": 1}


def test_send_swallows_connection_closed(loop):
    ws = FakeWs(fail_with=ConnectionClosedOK(None, None))
    s = Session(ws, loop, ("1.2.3.4", 5555))
    s.send({"type": "x"})
    time.sleep(0.1)
    # Loop must still be alive and serving work.
    fut = asyncio.run_coroutine_threadsafe(asyncio.sleep(0, result=42), loop)
    assert fut.result(timeout=1) == 42


def test_close_is_thread_safe(loop):
    ws = FakeWs()
    s = Session(ws, loop, ("1.2.3.4", 5555))
    s.close()
    assert _wait_for(lambda: ws.closed)


def test_defaults():
    s = Session(FakeWs(), asyncio.new_event_loop(), ("1.2.3.4", 1))
    assert s.authenticated is False
    assert s.device_id is None and s.device_name is None
    assert s.ip == "1.2.3.4"
