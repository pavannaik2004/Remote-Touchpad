"""Unit tests for server.auth: PIN manager, trusted-device store, authenticator."""
import json

import pytest

from server.auth import (
    LOCKOUT_SECONDS,
    MAX_BAD_PINS,
    Authenticator,
    PinManager,
    TrustedDeviceStore,
    make_proof,
)

TOKEN = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
NONCE = "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf"
PROOF = "b1489727b2602a0e047cb237580a4c795aaf9023c5bc6b0b865c7fa17e0a2367"


class FakeClock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


@pytest.fixture
def clock():
    return FakeClock()


@pytest.fixture
def pins(clock):
    return PinManager(clock=clock)


@pytest.fixture
def store(tmp_path):
    return TrustedDeviceStore(str(tmp_path / "trusted_devices.json"))


@pytest.fixture
def auth(store, pins):
    return Authenticator(store, pins)


def _wrong(pin: str) -> str:
    return "000000" if pin != "000000" else "111111"


# ── make_proof ────────────────────────────────────────────────────────────────

def test_make_proof_matches_shared_vector():
    assert make_proof(TOKEN, NONCE) == PROOF


# ── PinManager ────────────────────────────────────────────────────────────────

def test_pin_is_six_digits_and_regenerate_changes_it(pins):
    assert len(pins.pin) == 6 and pins.pin.isdigit()
    seen = {pins.regenerate() for _ in range(20)}
    assert len(seen) >= 2
    assert all(len(p) == 6 and p.isdigit() for p in seen)


def test_check_ok_and_bad(pins):
    assert pins.check("1.1.1.1", pins.pin) == "ok"
    assert pins.check("1.1.1.1", _wrong(pins.pin)) == "bad_pin"


def test_five_bad_pins_lock_ip_for_60s(pins, clock):
    bad = _wrong(pins.pin)
    for _ in range(MAX_BAD_PINS):
        assert pins.check("1.1.1.1", bad) == "bad_pin"
    assert pins.check("1.1.1.1", pins.pin) == "locked"
    assert pins.check("2.2.2.2", pins.pin) == "ok"
    clock.t += LOCKOUT_SECONDS + 0.1
    assert pins.check("1.1.1.1", pins.pin) == "ok"


def test_ok_resets_bad_count(pins):
    bad = _wrong(pins.pin)
    for _ in range(MAX_BAD_PINS - 1):
        pins.check("1.1.1.1", bad)
    assert pins.check("1.1.1.1", pins.pin) == "ok"
    for _ in range(MAX_BAD_PINS - 1):
        assert pins.check("1.1.1.1", bad) == "bad_pin"
    assert pins.check("1.1.1.1", pins.pin) == "ok"


# ── TrustedDeviceStore ────────────────────────────────────────────────────────

def test_store_add_persists_and_reloads(store, tmp_path):
    token = store.add("d1", "Pixel 7")
    assert len(token) == 64
    int(token, 16)  # valid hex
    reloaded = TrustedDeviceStore(str(tmp_path / "trusted_devices.json"))
    rec = reloaded.get("d1")
    assert rec["token"] == token
    assert rec["name"] == "Pixel 7"
    assert rec["paired_at"] and rec["last_seen"]


def test_store_corrupt_file_starts_empty(tmp_path):
    path = tmp_path / "trusted_devices.json"
    path.write_text("{not json")
    s = TrustedDeviceStore(str(path))
    assert s.all() == {}


def test_store_missing_file_starts_empty(tmp_path):
    s = TrustedDeviceStore(str(tmp_path / "nope" / "trusted_devices.json"))
    assert s.all() == {}


def test_store_remove_and_clear(store):
    store.add("d1", "A")
    store.add("d2", "B")
    store.remove("d1")
    assert store.get("d1") is None
    assert store.get("d2") is not None
    store.remove("missing")  # no error
    store.clear()
    assert store.all() == {}


# ── Authenticator ─────────────────────────────────────────────────────────────

def _pair(auth, pins, device_id="d1", pin=None):
    return auth.handle(
        {"type": "pair", "device_id": device_id, "device_name": "Pixel",
         "pin": pins.pin if pin is None else pin},
        NONCE,
        "1.2.3.4",
    )


def test_new_nonce_is_32_hex(auth):
    n = auth.new_nonce()
    assert len(n) == 32
    int(n, 16)
    assert auth.new_nonce() != n


def test_pair_with_correct_pin(auth, pins, store):
    old_pin = pins.pin
    r = _pair(auth, pins)
    assert r.ok
    assert r.reply["type"] == "auth_ok"
    assert len(r.reply["token"]) == 64
    assert r.device_id == "d1" and r.device_name == "Pixel"
    assert store.get("d1")["token"] == r.reply["token"]
    assert pins.pin != old_pin


def test_pair_with_wrong_pin(auth, pins):
    bad = _wrong(pins.pin)
    r = _pair(auth, pins, pin=bad)
    assert not r.ok
    assert r.reply == {"type": "auth_fail", "reason": "bad_pin"}
    for _ in range(MAX_BAD_PINS - 1):
        _pair(auth, pins, pin=bad)
    assert _pair(auth, pins).reply == {"type": "auth_fail", "reason": "locked"}


def test_hello_with_valid_proof(auth, pins, store):
    token = _pair(auth, pins).reply["token"]
    before = store.get("d1")["last_seen"]
    store._devices["d1"]["last_seen"] = "2000-01-01T00:00:00"
    r = auth.handle(
        {"type": "hello", "device_id": "d1", "device_name": "Pixel",
         "proof": make_proof(token, NONCE)},
        NONCE,
        "1.2.3.4",
    )
    assert r.ok
    assert r.reply == {"type": "auth_ok"}
    assert store.get("d1")["last_seen"] != "2000-01-01T00:00:00"
    assert before


def test_hello_unknown_device_or_bad_proof(auth, pins):
    r = auth.handle(
        {"type": "hello", "device_id": "ghost", "device_name": "X", "proof": PROOF},
        NONCE, "1.2.3.4",
    )
    assert r.reply == {"type": "auth_fail", "reason": "unknown_device"}
    _pair(auth, pins)
    r = auth.handle(
        {"type": "hello", "device_id": "d1", "device_name": "X", "proof": "ab" * 32},
        NONCE, "1.2.3.4",
    )
    assert r.reply == {"type": "auth_fail", "reason": "unknown_device"}
    r = auth.handle(
        {"type": "hello", "device_id": "d1", "device_name": "X", "proof": ""},
        NONCE, "1.2.3.4",
    )
    assert r.reply == {"type": "auth_fail", "reason": "unknown_device"}


@pytest.mark.parametrize(
    "packet",
    [
        {"type": "move", "dx": 1, "dy": 1},
        {},
        {"type": "pair"},
        {"type": "pair", "device_id": "d1", "device_name": "X", "pin": 123456},
        {"type": "hello", "device_id": "d1"},
        {"type": "pair", "device_id": "", "device_name": "X", "pin": "123456"},
    ],
)
def test_bad_request(auth, packet):
    r = auth.handle(packet, NONCE, "1.2.3.4")
    assert not r.ok
    assert r.reply == {"type": "auth_fail", "reason": "bad_request"}


def test_device_name_truncated(auth, pins, store):
    auth.handle(
        {"type": "pair", "device_id": "d1", "device_name": "x" * 200, "pin": pins.pin},
        NONCE, "1.2.3.4",
    )
    assert len(store.get("d1")["name"]) == 64


def test_store_file_is_json_with_records(store, tmp_path):
    store.add("d1", "A")
    data = json.loads((tmp_path / "trusted_devices.json").read_text())
    assert set(data["d1"]) == {"token", "name", "paired_at", "last_seen"}


# ── Callbacks (GUI hooks) ─────────────────────────────────────────────────────

def test_pin_on_change_fires_on_regenerate():
    seen = []
    p = PinManager(on_change=seen.append)
    assert seen == []
    new = p.regenerate()
    assert seen == [new]


def test_on_paired_fires_with_id_and_name(store, pins):
    seen = []
    a = Authenticator(store, pins, on_paired=lambda i, n: seen.append((i, n)))
    a.handle({"type": "pair", "device_id": "d1", "device_name": "Pixel",
              "pin": pins.pin}, NONCE, "1.2.3.4")
    assert seen == [("d1", "Pixel")]


def test_on_paired_not_fired_on_bad_pin(store, pins):
    seen = []
    a = Authenticator(store, pins, on_paired=lambda i, n: seen.append((i, n)))
    a.handle({"type": "pair", "device_id": "d1", "device_name": "Pixel",
              "pin": _wrong(pins.pin)}, NONCE, "1.2.3.4")
    assert seen == []


def test_raising_callback_does_not_break_pair(store, pins):
    def boom(*_):
        raise RuntimeError("ui exploded")
    a = Authenticator(store, pins, on_paired=boom)
    r = a.handle({"type": "pair", "device_id": "d1", "device_name": "Pixel",
                  "pin": pins.pin}, NONCE, "1.2.3.4")
    assert r.ok


def test_raising_pin_callback_does_not_break_regenerate():
    def boom(_):
        raise RuntimeError("ui exploded")
    p = PinManager(on_change=boom)
    assert len(p.regenerate()) == 6
