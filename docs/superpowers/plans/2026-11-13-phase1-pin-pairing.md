# Phase 1 — Two-way protocol + PIN pairing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Only phones that know the PC's 6-digit PIN (once) can connect; afterwards they reconnect silently with a saved token, and the server gains a channel to talk back to the phone.

**Architecture:** On every WebSocket connect the server sends a `challenge` nonce; the first client frame must be `hello` (HMAC proof from a stored token) or `pair` (PIN). Auth logic is pure Python in `server/auth.py`; `ws_server.py` runs the gate, then the existing frame loop. A `Session` object gives a thread-safe `send()` for later phases. The Flutter `WebSocketService` runs the handshake inside `connect()` and exposes incoming messages and a status enum.

**Tech Stack:** Python 3.12, websockets 16 (new asyncio API), `secrets`/`hmac`; Flutter/Dart, `crypto`, `device_info_plus`, `shared_preferences`.

**Spec:** `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md` (Phase 1 section)

## Global Constraints

- PIN: 6 decimal digits from `secrets`; regenerated at every server start and after every successful pair.
- Lockout: 5 bad PINs from one IP → that IP gets `locked` for 60 s.
- Handshake timeout: 10 s server-side for the first client frame.
- Proof: `HMAC-SHA256(key = bytes.fromhex(token), msg = bytes.fromhex(nonce))`, lowercase hex. Token = 32 random bytes (64 hex). Nonce = 16 random bytes (32 hex).
- Shared test vector (both languages): token `000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f`, nonce `a0a1a2a3a4a5a6a7a8a9aaabacadaeaf` → proof `b1489727b2602a0e047cb237580a4c795aaf9023c5bc6b0b865c7fa17e0a2367`.
- PIN and proof comparisons use `hmac.compare_digest`.
- `trusted_devices.json` holds secrets: it lives next to `settings.json` and must be git-ignored.
- `CommandParser` still never raises; held-input release on disconnect (`on_client_disconnected`) stays in `_handle_connection`'s `finally`.
- Protocol docs updated in all three places (`ws_server.py`, `command_parser.py`, `websocket_service.dart`) plus CLAUDE.md.

**Deliberate deviations from the spec (call these out in review):**
- The first client frame must be `hello`/`pair`; anything else gets `auth_fail` `bad_request` and a close (stricter than "dropped").
- Reasons are `unknown_device | bad_pin | locked | bad_request`. `revoked` is folded into `unknown_device` — the server cannot tell "forgotten" from "never paired", and the phone's response (show PIN prompt) is identical.
- `CommandParser` signature is unchanged in this phase; `session` is threaded in when the first replying packet arrives (Phase 5).

## Review Focus

1. **Wrong proof from a known device** (token mismatch after reinstall of server store) → `unknown_device`, phone shows PIN prompt, never loops reconnecting. Test in Task 1 + Task 5.
2. **Corrupt / missing `trusted_devices.json`** → server starts with an empty store, logs a warning, doesn't crash. Test in Task 1.
3. **Client connects and sends nothing** → server closes after 10 s, no `release_all` side effects beyond the normal finally. Test in Task 3 (timeout patched short).
4. **Server restarts while phone is on touchpad** → reconnect with token succeeds without user action; if the device was forgotten, the touchpad returns to ConnectScreen with the PIN prompt rather than spinning "Reconnecting…". Test in Task 5 (fake server) + manual.
5. **Non-JSON / non-object first frame** → `bad_request`, connection closed, server keeps serving others. Test in Task 3.

---

### Task 1: `server/auth.py` — PIN manager, trusted store, authenticator

**Files:**
- Create: `windows_server/server/auth.py`
- Test: `windows_server/tests/test_auth.py`
- Modify: `.gitignore` (add `windows_server/trusted_devices.json`)

**Interfaces:**
- Produces:
  - Constants `PIN_LENGTH = 6`, `MAX_BAD_PINS = 5`, `LOCKOUT_SECONDS = 60.0`, `HANDSHAKE_TIMEOUT = 10.0`
  - `make_proof(token_hex: str, nonce_hex: str) -> str`
  - `class PinManager(clock: Callable[[], float] = time.monotonic)`: `.pin -> str` (property), `.regenerate() -> str`, `.check(ip: str, pin: str) -> Literal["ok","bad_pin","locked"]`
  - `class TrustedDeviceStore(path: str)`: `.get(device_id) -> dict | None`, `.add(device_id, name) -> str` (new token), `.touch(device_id) -> None` (updates `last_seen`), `.remove(device_id) -> None`, `.clear() -> None`, `.all() -> dict[str, dict]`. Record shape: `{"token","name","paired_at","last_seen"}` (ISO-8601 strings). Persists on every mutation via temp file + `os.replace`. Thread-safe (one `threading.Lock`).
  - `@dataclass AuthResult(ok: bool, reply: dict, device_id: str | None = None, device_name: str | None = None)`
  - `class Authenticator(store: TrustedDeviceStore, pins: PinManager)`: `.new_nonce() -> str`, `.handle(packet: dict, nonce: str, ip: str) -> AuthResult`

- [ ] **Step 1: Write failing tests** in `tests/test_auth.py` (use `tmp_path` for the store, a mutable fake clock list for `PinManager`):
  - `test_make_proof_matches_shared_vector` — asserts the Global Constraints vector.
  - `test_pin_is_six_digits_and_regenerate_changes_it` — `len(pin)==6`, `pin.isdigit()`; regenerate 20× yields ≥2 distinct values.
  - `test_check_ok_and_bad` — correct → `"ok"`, wrong → `"bad_pin"`.
  - `test_five_bad_pins_lock_ip_for_60s` — 5× bad → 6th call (even with correct PIN) `"locked"`; other IP still `"ok"`; advance clock 60.1 s → correct PIN `"ok"`.
  - `test_ok_resets_bad_count` — 4 bad, 1 ok, 4 bad → not locked.
  - `test_store_add_persists_and_reloads` — `add` returns 64-hex token; new `TrustedDeviceStore(same path).get(id)["token"] == token`, `name` kept.
  - `test_store_corrupt_file_starts_empty` — write `"{not json"` to path; constructor doesn't raise; `.all() == {}`.
  - `test_store_remove_and_clear`.
  - `test_pair_with_correct_pin` — `handle({"type":"pair","device_id":"d1","device_name":"Pixel","pin":pins.pin}, nonce, "1.2.3.4")` → `ok`, `reply["type"]=="auth_ok"`, `len(reply["token"])==64`, store has `d1`, and `pins.pin` changed.
  - `test_pair_with_wrong_pin` → `reply == {"type":"auth_fail","reason":"bad_pin"}`; `locked` after 5.
  - `test_hello_with_valid_proof` — pair first, then `hello` with `make_proof(token, nonce)` → ok, reply `{"type":"auth_ok"}` (no token key), `last_seen` updated.
  - `test_hello_unknown_device_or_bad_proof` → both `reason == "unknown_device"`.
  - `test_bad_request` — `{"type":"move"}`, `{}`, `{"type":"pair"}` (missing fields), non-string pin → `reason == "bad_request"`.

- [ ] **Step 2: Run** `cd windows_server && python -m pytest tests/test_auth.py -v` — Expected: FAIL (`ModuleNotFoundError: server.auth`).

- [ ] **Step 3: Implement `server/auth.py`** per the Interfaces block. `device_name` is truncated to 64 chars. `handle` never raises (wrap field coercion; any failure → `bad_request`).

- [ ] **Step 4: Run** the same command — Expected: all PASS. Then `python -m pytest tests/ -q` — 36 existing + new pass.

- [ ] **Step 5: Commit** `git add .gitignore windows_server/server/auth.py windows_server/tests/test_auth.py && git commit -m "feat(server): PIN manager, trusted device store and authenticator"`

---

### Task 2: `server/session.py` — per-connection handle with thread-safe send

**Files:**
- Create: `windows_server/server/session.py`
- Test: `windows_server/tests/test_session.py`

**Interfaces:**
- Produces: `class Session(ws, loop: asyncio.AbstractEventLoop, remote_addr: tuple)` with attributes `device_id: str|None`, `device_name: str|None`, `authenticated: bool = False`; methods `send(msg: dict) -> None` (callable from any thread; schedules `ws.send(json.dumps(msg))` via `loop.call_soon_threadsafe`, swallows `ConnectionClosed` and logs other errors) and `close() -> None` (thread-safe `ws.close()`).

- [ ] **Step 1: Write failing tests** using a `FakeWs` with `async send(text)` appending to a list and `async close()` setting a flag; run a real loop in a background thread:
  - `test_send_from_other_thread_delivers_json` — `session.send({"type":"x"})` from main thread; after a short wait, `fake.sent == ['{"type": "x"}']` (compare via `json.loads`).
  - `test_send_swallows_connection_closed` — `FakeWs.send` raises `websockets.exceptions.ConnectionClosedOK(None, None)`; no exception escapes, loop still alive.
  - `test_close_is_thread_safe` — `session.close()` → `fake.closed is True`.
- [ ] **Step 2: Run** `python -m pytest tests/test_session.py -v` — Expected: FAIL (module missing).
- [ ] **Step 3: Implement** `server/session.py`.
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(server): Session with thread-safe send`

---

### Task 3: Auth gate in `ws_server.py`

**Files:**
- Modify: `windows_server/server/ws_server.py` (`WebSocketServer.__init__`, `_handle_connection`, `WebSocketServerThread`, module docstring)
- Modify: `windows_server/server/command_parser.py` (docstring protocol block only)
- Test: `windows_server/tests/test_ws_server.py`

**Interfaces:**
- Consumes: `Authenticator`, `HANDSHAKE_TIMEOUT` (Task 1); `Session` (Task 2).
- Produces:
  - `WebSocketServer(parser, auth: Authenticator, host=..., port=..., server_name: str = socket.gethostname())`; `.sessions: set[Session]`; `.disconnect_all() -> None` (call on the loop thread).
  - `WebSocketServerThread(parser, auth, host, port, server_name=...)`; `.disconnect_all() -> None` (thread-safe, via `call_soon_threadsafe`).
  - Wire: first server frame `{"type":"challenge","nonce":<hex32>,"server_name":<str>,"proto":2}`.

Connection flow in `_handle_connection`: send challenge → `await asyncio.wait_for(ws.recv(), HANDSHAKE_TIMEOUT)` (timeout → `ws.close(4408, "auth timeout")`, return) → parse JSON (failure or non-dict → `auth_fail bad_request`) → `auth.handle(packet, nonce, ip)` → send `result.reply` → on failure `ws.close(4401, reason)` and return → on success set session fields, add to `self.sessions`, log `"Device '%s' authenticated from %s"`, run the existing frame loop unchanged. `finally`: discard from `sessions`, then existing `on_client_disconnected()` + log. Read the timeout through the module (`auth.HANDSHAKE_TIMEOUT` attribute lookup at call time) so tests can monkeypatch it.

- [ ] **Step 1: Write failing integration tests** in `tests/test_ws_server.py`. Helper: start `WebSocketServer(CommandParser(FakeExecutor()), auth, host="127.0.0.1", port=0)` inside `asyncio.run(...)` — to get the bound port, factor `start()` so the `serve()` object is stored on `self._server` before awaiting stop (tests read `server._server.sockets[0].getsockname()[1]`). Client: `websockets.asyncio.client.connect`. Reuse `FakeExecutor` from `test_command_parser.py` (move it to `tests/conftest.py`).
  - `test_first_frame_is_challenge` — keys `type,nonce,server_name,proto`; `proto == 2`; nonce 32 hex.
  - `test_pair_then_move_is_executed` — pair with correct PIN → `auth_ok` with token; then send `{"type":"move","dx":1,"dy":2}`; executor records `("move",(1.0,2.0))`.
  - `test_wrong_pin_closes_with_auth_fail` — reply `bad_pin`; next `recv()` raises `ConnectionClosed` with code 4401.
  - `test_packets_before_auth_are_not_executed` — first frame `{"type":"move",...}` → `bad_request`, closed, executor has no `move`.
  - `test_invalid_json_first_frame` → `bad_request`.
  - `test_handshake_timeout` — monkeypatch `server.auth.HANDSHAKE_TIMEOUT = 0.2`; send nothing → closed with 4408.
  - `test_hello_reconnect_with_token` — pair, disconnect, reconnect with `hello` + `make_proof` → `auth_ok`.
  - `test_disconnect_all_closes_authenticated_sessions`.
- [ ] **Step 2: Run** `python -m pytest tests/test_ws_server.py -v` — Expected: FAIL (constructor signature / no challenge).
- [ ] **Step 3: Implement** the flow above; update the protocol docstrings in `ws_server.py` and `command_parser.py` with the five new frames (challenge, hello, pair, auth_ok, auth_fail) and a "server → client" heading; delete the "server never replies" wording.
- [ ] **Step 4: Run** `python -m pytest tests/ -q` — Expected: all PASS.
- [ ] **Step 5: Commit** `feat(server): challenge/response auth gate on every WebSocket connection`

---

### Task 4: Wire auth into GUI, headless entry point and beacon

**Files:**
- Modify: `windows_server/gui/app.py` (init, `_build_ip_card`, `_start_server`, new `_poll_pin`, `_regen_pin`, `_forget_devices`)
- Modify: `windows_server/main.py`
- Modify: `windows_server/server/broadcast.py` (beacon + docstring)
- Test: `windows_server/tests/test_broadcast.py`

**Interfaces:**
- Consumes: `PinManager`, `TrustedDeviceStore`, `Authenticator` (Task 1); `WebSocketServerThread(..., auth)` / `.disconnect_all()` (Task 3).
- Produces: `TRUSTED_FILE = os.path.join(_BASE_DIR, "trusted_devices.json")` in `gui/app.py`; beacon `REMOTE_TOUCHPAD:<ip>:<port>:<hostname>` via `BroadcastService(server_ip, server_port, server_name: str = socket.gethostname())`, with `:` stripped from the hostname.

- [ ] **Step 1: Write failing test** `test_beacon_includes_hostname` — factor message building into `BroadcastService._message() -> bytes`; assert `BroadcastService("10.0.0.5", 5000, server_name="MY-PC")._message() == b"REMOTE_TOUCHPAD:10.0.0.5:5000:MY-PC"`, and that `server_name="A:B"` yields a message ending in `b":AB"`.
- [ ] **Step 2: Run** `python -m pytest tests/test_broadcast.py -v` — Expected: FAIL.
- [ ] **Step 3: Implement** the beacon change.
- [ ] **Step 4: GUI.** In `RemoteTouchpadApp.__init__` create one `TrustedDeviceStore(TRUSTED_FILE)`, `PinManager()`, `Authenticator` (they outlive server restarts). `_start_server` calls `self._pins.regenerate()` and passes `self._auth` to `WebSocketServerThread`. In `_build_ip_card` add a second row under the IP: label `PIN  482 913` (`FONT_PORT`, `M3["primary"]`, digits grouped 3+3) and two text-link labels "New PIN" and "Forget devices" (hand cursor, `<Button-1>` bindings). `_poll_pin` runs every 500 ms via `after` and refreshes the label when `self._pins.pin` changed (the pin rotates on the server thread after a pair — never touch Tk from there). "New PIN" → `regenerate()`. "Forget devices" → `messagebox.askyesno` confirm → `store.clear()` + `self._manager.disconnect_all()` if running + log `"All trusted devices forgotten"`.
- [ ] **Step 5: Headless.** `main.py` builds the same three objects with the store at `os.path.join(<dir of exe if frozen else main.py>, "trusted_devices.json")`, passes `auth` to `WebSocketServer`, and logs `"PIN       : 482 913"` in the banner.
- [ ] **Step 6: Run** `python -m pytest tests/ -q` — PASS; then smoke-run `python main.py` for 3 s (`timeout 3 python main.py`): banner shows a PIN, no traceback.
- [ ] **Step 7: Commit** `feat(server): show PIN in GUI and console, forget devices, hostname in beacon`

---

### Task 5: Client handshake — `DeviceIdentity` + `WebSocketService`

**Files:**
- Modify: `flutter_app/pubspec.yaml` (add `crypto: ^3.0.6`, `device_info_plus: ^11.0.0` — use the latest versions `flutter pub add` resolves)
- Create: `flutter_app/lib/services/device_identity.dart`
- Modify: `flutter_app/lib/services/websocket_service.dart`
- Test: `flutter_app/test/websocket_service_test.dart`, `flutter_app/test/device_identity_test.dart`

**Interfaces:**
- Produces:
  - `String makeProof(String tokenHex, String nonceHex)` (top-level in `device_identity.dart`).
  - `class DeviceIdentity { static Future<DeviceIdentity> load({String? deviceName}); String get deviceId; String get deviceName; String? tokenFor(String host, int port); Future<void> saveToken(String host, int port, String token); Future<void> clearToken(String host, int port); }` — prefs keys `device_id`, `token:<host>:<port>`; `deviceId` = 16 bytes `Random.secure()` hex, created once; `deviceName` from `device_info_plus` `AndroidDeviceInfo.model` (fallback `'Android device'`; the `deviceName` param overrides for tests).
  - `class AuthException implements Exception { final String reason; }` (reasons as Global Constraints).
  - `enum ConnStatus { connecting, connected, reconnecting, unauthorized, disconnected }`
  - `WebSocketService({DeviceIdentity? identity})` — identity loaded lazily if null; `Future<void> connect(String host, int port, {String? pin})`; `Stream<ConnStatus> get status`; `Stream<Map<String, dynamic>> get messages` (frames after `auth_ok`); `String? get serverName` (from challenge). Existing `connectionState` (bool) and `isConnected` keep their meaning.

Handshake inside `_doConnect` (one `listen` per socket, a `Completer<void>` for the handshake, 6 s timeout): on `challenge` → store `serverName`; if a pin is pending send `{"type":"pair","device_id","device_name","pin"}`, else `{"type":"hello","device_id","device_name","proof": makeProof(token ?? "", nonce)}` (an empty/missing token sends `proof:""` and lets the server reject). `auth_ok` → save `token` if present, clear pending pin, emit `connected` + `true`, complete. `auth_fail` → `AuthException(reason)`: for `unknown_device` also `clearToken`; set `_running = false`, emit `unauthorized`, **no reconnect**, rethrow. Network errors keep today's reconnect behaviour and emit `reconnecting`. After auth, decoded JSON objects go to `messages`.

- [ ] **Step 1: Write failing tests.** `device_identity_test.dart` (with `SharedPreferences.setMockInitialValues({})`): `makeProof` equals the shared vector; `deviceId` is 32 hex and stable across two `load()`s; token save/read/clear round-trip. `websocket_service_test.dart` spins a fake server per test (`HttpServer.bind('127.0.0.1', 0)` + `WebSocketTransformer.upgrade`) that sends a fixed challenge and scripts replies:
  - `pair success stores token and later hello uses it` — connect with `pin:'123456'` → fake sees `pair` with that pin → replies `auth_ok` + token; `disconnect()`; connect again without pin → fake receives `hello` whose `proof == makeProof(token, nonce)`.
  - `auth_fail bad_pin throws AuthException and does not reconnect` — status stream ends with `unauthorized`; fake sees exactly one connection after 3 s.
  - `unknown_device clears stored token`.
  - `messages after auth_ok are surfaced` — fake sends `{"type":"ping_test"}` after `auth_ok`; `messages.first` matches.
- [ ] **Step 2: Run** `flutter test test/device_identity_test.dart test/websocket_service_test.dart` — Expected: FAIL.
- [ ] **Step 3: Implement** both files; update the protocol doc comment in `websocket_service.dart` (add the five handshake frames, drop "server sends nothing").
- [ ] **Step 4: Run** `flutter test test/device_identity_test.dart test/websocket_service_test.dart test/gesture_recognizer_test.dart && flutter analyze` — Expected: PASS, no analyzer issues.
- [ ] **Step 5: Commit** `feat(app): pairing handshake, device identity and incoming message stream`

---

### Task 6: PIN prompt, unauthorized handling, server names in the UI

**Files:**
- Modify: `flutter_app/lib/screens/connect_screen.dart` (`_connect`, chip list)
- Create: `flutter_app/lib/widgets/pin_dialog.dart`
- Modify: `flutter_app/lib/services/udp_discovery_service.dart` (`discover()` yields `DiscoveredServer`)
- Modify: `flutter_app/lib/screens/touchpad_screen.dart` (listen to `status`)
- Test: `flutter_app/test/udp_discovery_test.dart`

**Interfaces:**
- Consumes: `AuthException`, `ConnStatus`, `WebSocketService.connect(..., pin:)` (Task 5).
- Produces: `class DiscoveredServer { final String ip; final String? name; }` and top-level `DiscoveredServer? parseBeacon(String raw, String senderIp)` (extracted from the inline parsing so it can be tested); `Future<String?> showPinDialog(BuildContext context, {String? error, String? serverName})` returning the 6 digits or null on cancel.

- [ ] **Step 1: Write failing tests** for `parseBeacon`: 4-part beacon → ip + name `"MY-PC"`; legacy 3-part → ip, `name == null`; raw IP string → that ip; dedupe stays in `discover()` keyed by ip.
- [ ] **Step 2: Run** `flutter test test/udp_discovery_test.dart` — FAIL.
- [ ] **Step 3: Implement** `parseBeacon`/`DiscoveredServer`; ConnectScreen chips show `name` (ip underneath, small) when present.
- [ ] **Step 4: PIN flow in `_connect`.** Catch `AuthException`: `unknown_device` → `showPinDialog(serverName: _wsService.serverName)`; `bad_pin` → re-show with error `"Wrong PIN — check the number on your PC"`; `locked` → error message `"Too many wrong attempts. Try again in a minute."` (no dialog); `bad_request` → generic error. A non-null dialog result retries `connect(ip, port, pin: pin)`; loop until success, cancel, or `locked`. `pin_dialog.dart`: single `TextField` (`keyboardType: number`, `maxLength: 6`, digits-only formatter, large letter-spaced font, autofocus), Cancel / Connect (Connect enabled at 6 digits), styled with `AppTheme`.
- [ ] **Step 5: Touchpad.** `TouchpadScreen` subscribes to `wsService.status`; on `ConnStatus.unauthorized` it calls the existing `_disconnect()` and shows a SnackBar on the new route: `"This PC no longer trusts this phone — enter the PIN to pair again."` (pass the message to `ConnectScreen` via an optional `initialError` constructor param).
- [ ] **Step 6: Run** `flutter test test/udp_discovery_test.dart test/websocket_service_test.dart test/gesture_recognizer_test.dart && flutter analyze` — PASS.
- [ ] **Step 7: Commit** `feat(app): PIN prompt, re-pair on revoke, show server names`

---

### Task 7: Docs + end-to-end check

**Files:**
- Modify: `CLAUDE.md` (wire-protocol block: handshake frames, "server never replies" removed; threading-model note on `Session`; "Config and settings": `trusted_devices.json`), `README.md` (pairing how-to)

> CLAUDE.md and README.md already carry the user's uncommitted edits. Stage **only this task's hunks** with `git add -p` — never `git add` the whole file. If hunks can't be separated cleanly, stop and ask.

- [ ] **Step 1: Update docs** as listed.
- [ ] **Step 2: Full verification**
  - `cd windows_server && python -m pytest tests/ -v` → all pass.
  - `cd flutter_app && flutter analyze && flutter test` → only the known `widget_test.dart` `!timersPending` failure.
- [ ] **Step 3: Manual on hardware** (`python main_gui.py` + `flutter run`): fresh app → PIN prompt → wrong PIN shows error → 5 wrong → locked message → after 60 s correct PIN connects and PIN on PC rotates → kill & reopen app → connects with no prompt → toggle server off/on → touchpad reconnects by itself → "Forget devices" → phone returns to ConnectScreen with re-pair message.
- [ ] **Step 4: Commit** `docs: document pairing handshake and trusted devices`
