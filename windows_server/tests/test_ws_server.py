"""Integration tests for the WebSocket auth gate.

Each test runs a real WebSocketServer on an ephemeral localhost port inside
asyncio.run() and talks to it with the websockets client.
"""
import asyncio
import json

import pytest
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

import server.auth as auth_mod
from server.auth import Authenticator, PinManager, TrustedDeviceStore, make_proof
from server.command_parser import CommandParser
from server.ws_server import WebSocketServer
from tests.fakes import FakeClipboard, FakeExecutor


@pytest.fixture
def auth(tmp_path):
    return Authenticator(
        TrustedDeviceStore(str(tmp_path / "trusted_devices.json")), PinManager()
    )


def run_with_server(auth, body, clipboard=None, files=None, **kwargs):
    """Start a server, run `body(url, srv, executor)`, stop the server."""
    async def main():
        executor = FakeExecutor()
        srv = WebSocketServer(
            CommandParser(executor, clipboard=clipboard, files=files), auth,
            host="127.0.0.1", port=0,
            server_name="TEST-PC", **kwargs,
        )
        task = asyncio.create_task(srv.start())
        for _ in range(200):
            if srv._server is not None:
                break
            await asyncio.sleep(0.01)
        port = srv._server.sockets[0].getsockname()[1]
        try:
            await body(f"ws://127.0.0.1:{port}", srv, executor)
        finally:
            srv.request_stop()
            await asyncio.wait_for(task, 5)
    asyncio.run(main())


async def recv_json(ws):
    return json.loads(await asyncio.wait_for(ws.recv(), 3))


async def wait_until(cond, timeout=2.0):
    for _ in range(int(timeout / 0.01)):
        if cond():
            return True
        await asyncio.sleep(0.01)
    return False


async def pair(ws, auth, device_id="d1"):
    challenge = await recv_json(ws)
    await ws.send(json.dumps({
        "type": "pair", "device_id": device_id, "device_name": "Pixel",
        "pin": auth._pins.pin,
    }))
    return challenge, await recv_json(ws)


async def expect_closed(ws, code):
    with pytest.raises(ConnectionClosed):
        await asyncio.wait_for(ws.recv(), 3)
    assert ws.close_code == code


def test_first_frame_is_challenge(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            c = await recv_json(ws)
            assert set(c) == {"type", "nonce", "server_name", "proto"}
            assert c["type"] == "challenge"
            assert c["proto"] == 2
            assert c["server_name"] == "TEST-PC"
            assert len(c["nonce"]) == 32
            int(c["nonce"], 16)
    run_with_server(auth, body)


def test_pair_then_move_is_executed(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            _, reply = await pair(ws, auth)
            assert reply["type"] == "auth_ok"
            assert len(reply["token"]) == 64
            await ws.send(json.dumps({"type": "move", "dx": 1, "dy": 2}))
            assert await wait_until(lambda: ("move", (1.0, 2.0)) in ex.calls)
    run_with_server(auth, body)


def test_wrong_pin_closes_with_auth_fail(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            wrong = "000000" if auth._pins.pin != "000000" else "111111"
            await ws.send(json.dumps({
                "type": "pair", "device_id": "d1", "device_name": "P", "pin": wrong,
            }))
            assert await recv_json(ws) == {"type": "auth_fail", "reason": "bad_pin"}
            await expect_closed(ws, 4401)
    run_with_server(auth, body)


def test_packets_before_auth_are_not_executed(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await ws.send(json.dumps({"type": "move", "dx": 5, "dy": 5}))
            assert await recv_json(ws) == {"type": "auth_fail", "reason": "bad_request"}
            await expect_closed(ws, 4401)
        await asyncio.sleep(0.05)
        assert not any(name == "move" for name, _ in ex.calls)
    run_with_server(auth, body)


def test_unauthenticated_disconnect_does_not_release_inputs(auth):
    """A stranger connecting and dropping must not be able to release a
    legitimate user's held drag/Ctrl."""
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await ws.send("not json")
            await recv_json(ws)
        await asyncio.sleep(0.1)
        assert ("release_all", ()) not in ex.calls
    run_with_server(auth, body)


def test_invalid_json_first_frame(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await ws.send("{nope")
            assert await recv_json(ws) == {"type": "auth_fail", "reason": "bad_request"}
            await expect_closed(ws, 4401)
    run_with_server(auth, body)


def test_non_object_first_frame(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await ws.send("[1, 2]")
            assert await recv_json(ws) == {"type": "auth_fail", "reason": "bad_request"}
    run_with_server(auth, body)


def test_handshake_timeout(auth, monkeypatch):
    monkeypatch.setattr(auth_mod, "HANDSHAKE_TIMEOUT", 0.2)

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await expect_closed(ws, 4408)
    run_with_server(auth, body)


def test_hello_reconnect_with_token(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            _, reply = await pair(ws, auth)
            token = reply["token"]
        async with connect(url) as ws:
            c = await recv_json(ws)
            await ws.send(json.dumps({
                "type": "hello", "device_id": "d1", "device_name": "Pixel",
                "proof": make_proof(token, c["nonce"]),
            }))
            assert await recv_json(ws) == {"type": "auth_ok"}
            await ws.send(json.dumps({"type": "click", "button": "left"}))
            assert await wait_until(lambda: ("click", ("left",)) in ex.calls)
    run_with_server(auth, body)


def test_authenticated_disconnect_releases_inputs(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
        assert await wait_until(lambda: ("release_all", ()) in ex.calls)
        assert await wait_until(lambda: not srv.sessions)
    run_with_server(auth, body)


def test_disconnect_all_closes_authenticated_sessions(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            assert await wait_until(lambda: len(srv.sessions) == 1)
            s = next(iter(srv.sessions))
            assert s.authenticated and s.device_id == "d1" and s.device_name == "Pixel"
            srv.disconnect_all()
            with pytest.raises(ConnectionClosed):
                await asyncio.wait_for(ws.recv(), 3)
    run_with_server(auth, body)


# ── GUI hooks ─────────────────────────────────────────────────────────────────

def test_on_ready_reports_bound_port(auth):
    seen = []

    async def body(url, srv, ex):
        assert seen == [int(url.rsplit(":", 1)[1])]
    run_with_server(auth, body, on_ready=seen.append)


def test_sessions_changed_on_auth_and_disconnect(auth):
    calls = []

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            assert await wait_until(lambda: len(calls) >= 1)
            assert srv.connected_device_ids() == {"d1"}
        n = len(calls)
        assert await wait_until(lambda: len(calls) > n)
        assert srv.connected_device_ids() == set()
    run_with_server(auth, body, on_sessions_changed=lambda: calls.append(1))


def test_unauthenticated_connection_does_not_fire_sessions_changed(auth):
    calls = []

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await recv_json(ws)
            await ws.send("{bad")
            await recv_json(ws)
        await asyncio.sleep(0.1)
        assert calls == []
    run_with_server(auth, body, on_sessions_changed=lambda: calls.append(1))


def test_disconnect_device_closes_only_that_device(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws1, connect(url) as ws2:
            await pair(ws1, auth, device_id="d1")
            await pair(ws2, auth, device_id="d2")
            assert await wait_until(lambda: srv.connected_device_ids() == {"d1", "d2"})
            srv.disconnect_device("d1")
            with pytest.raises(ConnectionClosed):
                await asyncio.wait_for(ws1.recv(), 3)
            s2 = next(s for s in srv.sessions if s.device_id == "d2")
            s2.send({"type": "still_here"})
            assert await recv_json(ws2) == {"type": "still_here"}
    run_with_server(auth, body)


def test_stale_session_of_same_device_keeps_the_laser(auth):
    # Wi-Fi blip: the phone reconnects while its old socket is still open on
    # the server. When the old one finally drops, the laser must stay on.
    async def body(url, srv, ex):
        old = await connect(url)
        await pair(old, auth, device_id="d1")
        async with connect(url) as new:
            await pair(new, auth, device_id="d1")
            assert await wait_until(lambda: len(srv.sessions) == 2)
            await old.close()
            assert await wait_until(lambda: len(srv.sessions) == 1)
            assert await wait_until(
                lambda: ("release_all", (), {"keep_device_state": True}) in ex.calls)
            assert ("release_all", ()) not in ex.calls
    run_with_server(auth, body)


def test_other_device_disconnect_still_releases_the_laser(auth):
    async def body(url, srv, ex):
        async with connect(url) as keep:
            await pair(keep, auth, device_id="d1")
            async with connect(url) as gone:
                await pair(gone, auth, device_id="d2")
            assert await wait_until(lambda: ("release_all", ()) in ex.calls)
    run_with_server(auth, body)


def test_clipboard_get_reply_reaches_the_phone(auth):
    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            await ws.send(json.dumps({"type": "clipboard_get"}))
            assert await recv_json(ws) == {
                "type": "clipboard", "text": "pc text", "truncated": False}
    run_with_server(auth, body, clipboard=FakeClipboard())


def test_disconnect_drops_the_sessions_watch(auth):
    clip = FakeClipboard()

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            await ws.send(json.dumps({"type": "clipboard_watch", "on": True}))
            assert await wait_until(lambda: any(c[0] == "watch" for c in clip.calls))
        assert await wait_until(lambda: any(c[0] == "drop" for c in clip.calls))
        (watched,) = [c[1][0] for c in clip.calls if c[0] == "watch"]
        (dropped,) = [c[1][0] for c in clip.calls if c[0] == "drop"]
        assert watched is dropped
    run_with_server(auth, body, clipboard=clip)


def test_file_round_trip_saves_the_file(auth, tmp_path):
    import base64
    import os
    from server.file_receiver import CHUNK_SIZE, FileReceiver
    rx = FileReceiver(dest_dir=str(tmp_path))
    data = os.urandom(40_000)

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            await ws.send(json.dumps(
                {"type": "file_start", "id": "f1", "name": "v.bin", "size": len(data)}))
            for seq, off in enumerate(range(0, len(data), CHUNK_SIZE)):
                await ws.send(json.dumps({
                    "type": "file_chunk", "id": "f1", "seq": seq,
                    "data": base64.b64encode(data[off:off + CHUNK_SIZE]).decode()}))
            await ws.send(json.dumps({"type": "file_end", "id": "f1"}))
            assert await recv_json(ws) == {"type": "file_ack", "id": "f1", "seq": 0}
            assert await recv_json(ws) == {"type": "file_ack", "id": "f1", "seq": 1}
            assert await recv_json(ws) == {
                "type": "file_saved", "id": "f1", "name": "v.bin",
                "path": str(tmp_path / "v.bin")}
    try:
        run_with_server(auth, body, files=rx)
    finally:
        rx.shutdown()
    assert (tmp_path / "v.bin").read_bytes() == data


def test_disconnect_deletes_the_sockets_partial(auth, tmp_path):
    from server.file_receiver import FileReceiver
    rx = FileReceiver(dest_dir=str(tmp_path))

    async def body(url, srv, ex):
        async with connect(url) as ws:
            await pair(ws, auth)
            await ws.send(json.dumps(
                {"type": "file_start", "id": "f1", "name": "v.bin", "size": 100}))
            assert await wait_until(lambda: any(tmp_path.glob("*.rtp.part")))
        assert await wait_until(lambda: not any(tmp_path.glob("*.rtp.part")))
    try:
        run_with_server(auth, body, files=rx)
    finally:
        rx.shutdown()
