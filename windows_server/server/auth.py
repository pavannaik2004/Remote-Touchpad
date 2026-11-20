# ─────────────────────────────────────────────────────────────────
# server/auth.py  –  PIN pairing and trusted-device authentication
# ─────────────────────────────────────────────────────────────────
"""
Connection authentication for the WebSocket server.

Handshake (see ws_server.py for the wire format)
-------------------------------------------------
1. Server sends ``challenge`` with a fresh random nonce.
2. Client answers with exactly one of:
   * ``pair``  – carries the 6-digit PIN shown on the PC. On success the
     server mints a 32-byte token, stores it against the device id, and
     returns it in ``auth_ok``. The PIN then rotates.
   * ``hello`` – carries ``proof = HMAC-SHA256(token, nonce)`` from a token
     saved at an earlier pairing. The token itself never crosses the wire
     again, so a sniffed handshake cannot be replayed against a new nonce.
3. Anything else is ``auth_fail`` / ``bad_request``.

Everything here is pure logic with no I/O beyond the JSON store, so it is
unit-tested directly (tests/test_auth.py).
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import secrets
import threading
import time
from dataclasses import dataclass
from datetime import datetime
from typing import Callable, Literal, Optional

from utils.logger import get_logger

PIN_LENGTH = 6
MAX_BAD_PINS = 5
LOCKOUT_SECONDS = 60.0
HANDSHAKE_TIMEOUT = 10.0
MAX_DEVICE_NAME = 64

PinCheck = Literal["ok", "bad_pin", "locked"]


def make_proof(token_hex: str, nonce_hex: str) -> str:
    """HMAC-SHA256 keyed by the token bytes over the nonce bytes, lowercase hex."""
    return hmac.new(
        bytes.fromhex(token_hex), bytes.fromhex(nonce_hex), hashlib.sha256
    ).hexdigest()


def _now_iso() -> str:
    return datetime.now().isoformat(timespec="seconds")


def _safe_call(fn: Optional[Callable[..., None]], *args) -> None:
    """Invoke an observer callback; a broken observer must never break auth."""
    if fn is None:
        return
    try:
        fn(*args)
    except Exception as exc:
        get_logger("auth").error("callback %r failed: %s", fn, exc)


# ── PIN manager ───────────────────────────────────────────────────────────────

class PinManager:
    """Holds the current pairing PIN and a per-IP brute-force lockout table."""

    def __init__(
        self,
        clock: Callable[[], float] = time.monotonic,
        on_change: Optional[Callable[[str], None]] = None,
    ) -> None:
        self._clock = clock
        self._on_change = on_change
        self._lock = threading.Lock()
        self._pin = self._new_pin()
        self._bad: dict[str, int] = {}
        self._locked_until: dict[str, float] = {}

    @staticmethod
    def _new_pin() -> str:
        return "".join(secrets.choice("0123456789") for _ in range(PIN_LENGTH))

    @property
    def pin(self) -> str:
        return self._pin

    def regenerate(self) -> str:
        with self._lock:
            self._pin = self._new_pin()
            pin = self._pin
        _safe_call(self._on_change, pin)
        return pin

    def check(self, ip: str, pin: str) -> PinCheck:
        with self._lock:
            now = self._clock()
            until = self._locked_until.get(ip)
            if until is not None:
                if now < until:
                    return "locked"
                del self._locked_until[ip]
                self._bad.pop(ip, None)

            if hmac.compare_digest(pin.encode(), self._pin.encode()):
                self._bad.pop(ip, None)
                return "ok"

            count = self._bad.get(ip, 0) + 1
            self._bad[ip] = count
            if count >= MAX_BAD_PINS:
                self._locked_until[ip] = now + LOCKOUT_SECONDS
            return "bad_pin"


# ── Trusted device store ──────────────────────────────────────────────────────

class TrustedDeviceStore:
    """device_id → {token, name, paired_at, last_seen}, persisted as JSON."""

    def __init__(self, path: str) -> None:
        self._path = path
        self._lock = threading.Lock()
        self._log = get_logger(self.__class__.__name__)
        self._devices: dict[str, dict] = self._load()

    def _load(self) -> dict[str, dict]:
        if not os.path.exists(self._path):
            return {}
        try:
            with open(self._path, encoding="utf-8") as f:
                data = json.load(f)
            if not isinstance(data, dict):
                raise ValueError("top level is not an object")
            return {
                str(k): v for k, v in data.items()
                if isinstance(v, dict) and isinstance(v.get("token"), str)
            }
        except Exception as exc:
            self._log.warning(
                "Ignoring unreadable trusted-device file %s: %s", self._path, exc
            )
            return {}

    def _save(self) -> None:
        tmp = self._path + ".tmp"
        try:
            os.makedirs(os.path.dirname(self._path) or ".", exist_ok=True)
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self._devices, f, indent=2)
            os.replace(tmp, self._path)
        except Exception as exc:
            self._log.error("Could not save trusted devices: %s", exc)

    def get(self, device_id: str) -> Optional[dict]:
        with self._lock:
            rec = self._devices.get(device_id)
            return dict(rec) if rec is not None else None

    def add(self, device_id: str, name: str) -> str:
        token = secrets.token_hex(32)
        now = _now_iso()
        with self._lock:
            self._devices[device_id] = {
                "token": token, "name": name, "paired_at": now, "last_seen": now,
            }
            self._save()
        return token

    def touch(self, device_id: str) -> None:
        with self._lock:
            rec = self._devices.get(device_id)
            if rec is not None:
                rec["last_seen"] = _now_iso()
                self._save()

    def remove(self, device_id: str) -> None:
        with self._lock:
            if self._devices.pop(device_id, None) is not None:
                self._save()

    def clear(self) -> None:
        with self._lock:
            self._devices.clear()
            self._save()

    def all(self) -> dict[str, dict]:
        with self._lock:
            return {k: dict(v) for k, v in self._devices.items()}


# ── Authenticator ─────────────────────────────────────────────────────────────

@dataclass
class AuthResult:
    ok: bool
    reply: dict
    device_id: Optional[str] = None
    device_name: Optional[str] = None


def _fail(reason: str) -> AuthResult:
    return AuthResult(ok=False, reply={"type": "auth_fail", "reason": reason})


class Authenticator:
    def __init__(
        self,
        store: TrustedDeviceStore,
        pins: PinManager,
        on_paired: Optional[Callable[[str, str], None]] = None,
    ) -> None:
        self._store = store
        self._pins = pins
        self._on_paired = on_paired
        self._log = get_logger(self.__class__.__name__)

    def new_nonce(self) -> str:
        return secrets.token_hex(16)

    def handle(self, packet: dict, nonce: str, ip: str) -> AuthResult:
        """Evaluate the client's first frame. Never raises."""
        try:
            return self._handle(packet, nonce, ip)
        except Exception as exc:
            self._log.warning("Malformed auth frame from %s: %s", ip, exc)
            return _fail("bad_request")

    def _handle(self, packet: dict, nonce: str, ip: str) -> AuthResult:
        if not isinstance(packet, dict):
            return _fail("bad_request")
        ptype = packet.get("type")
        device_id = packet.get("device_id")
        device_name = packet.get("device_name", "")
        if (
            ptype not in ("pair", "hello")
            or not isinstance(device_id, str) or not device_id
            or not isinstance(device_name, str)
        ):
            return _fail("bad_request")
        device_name = device_name[:MAX_DEVICE_NAME]

        if ptype == "pair":
            pin = packet.get("pin")
            if not isinstance(pin, str):
                return _fail("bad_request")
            verdict = self._pins.check(ip, pin)
            if verdict != "ok":
                self._log.warning("Pairing rejected from %s: %s", ip, verdict)
                return _fail(verdict)
            token = self._store.add(device_id, device_name)
            self._pins.regenerate()
            self._log.info("Paired new device '%s' from %s", device_name, ip)
            _safe_call(self._on_paired, device_id, device_name)
            return AuthResult(
                ok=True, reply={"type": "auth_ok", "token": token},
                device_id=device_id, device_name=device_name,
            )

        # hello
        proof = packet.get("proof")
        if not isinstance(proof, str):
            return _fail("bad_request")
        rec = self._store.get(device_id)
        if rec is None:
            return _fail("unknown_device")
        expected = make_proof(rec["token"], nonce)
        if not hmac.compare_digest(proof.lower().encode(), expected.encode()):
            return _fail("unknown_device")
        self._store.touch(device_id)
        return AuthResult(
            ok=True, reply={"type": "auth_ok"},
            device_id=device_id, device_name=device_name or rec.get("name", ""),
        )
