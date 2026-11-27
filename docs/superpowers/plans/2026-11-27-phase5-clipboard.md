# Phase 5: Clipboard sync tab — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Clipboard tab on the phone that sends the phone clipboard to the PC, fetches the PC clipboard, and (with auto-receive on) gets every PC copy within ~0.5 s, without blocking input, echoing, or exceeding the 64 KB frame limit.

**Architecture:** A new `server/clipboard.py` owns all Windows clipboard access on one worker thread behind a job queue; it also polls the clipboard sequence number while any session watches. `CommandParser` becomes session-aware (`parse_and_execute(packet, session)`) so the three `clipboard_*` handlers can reply through `Session.send`. On the phone, `TabKind.clipboard` hosts `ClipboardBody`, which listens to `WebSocketService.messages`; history lives in a `ClipboardHistory` owned by `HomeShell`.

**Tech Stack:** Python 3.12, pywin32 (`win32clipboard`, `win32gui`), pytest; Flutter/Dart, `flutter/services.dart` `Clipboard`, shared_preferences, flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-27-phase5-clipboard-design.md` (amends Phase 5 of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`).

## Global Constraints

- Branch `feat/phase5-clipboard`. Never commit `CLAUDE.md`, `README.md`, `ARCHITECTURE.md`, `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`, `__pycache__/`, `build/`, `dist/`. `git add` explicit paths only.
- Frame cap **65 536** encoded bytes on both sides (`CLIPBOARD_MAX_FRAME` / `clipboardMaxFrame`). History max **20**. Watch poll **0.5 s**. `OpenClipboard` retry **5 × 20 ms**.
- `clipboard_watch.on` is strictly a JSON bool; `clipboard_set.text` strictly a string. Anything else is logged and dropped; `CommandParser` never raises.
- Never log clipboard content, only lengths.
- No clipboard OS call may run on the asyncio loop thread.
- `TabKind.clipboard` is a persisted name: never rename it. Pref key `clipboard.auto`, default `true`.
- Every new packet is documented in all three protocol blocks: `windows_server/server/ws_server.py`, `windows_server/server/command_parser.py`, `flutter_app/lib/services/websocket_service.dart`.
- Server tests: `cd windows_server && python -m pytest tests/ -v`. Client: `cd flutter_app && flutter analyze && flutter test`; only the known `test/widget_test.dart` failure is allowed.

## Review Focus

1. **The phone sends text while it is also watching.** The PC must not push that text back (Task 1, `test_set_is_not_echoed_to_watchers`).
2. **A huge or non-ASCII PC clipboard** (1 MB log, 40 000 × `é`, emoji). The frame must stay ≤ 65 536 bytes with `truncated: true`, cut on a code-point boundary (Task 1 `fit_text` tests; Task 4 Dart twin).
3. **Another app holds the clipboard open.** `get` answers `text:""`, the poll tries again next tick, and the worker thread stays alive (Task 1, `test_busy_clipboard_replies_empty_and_worker_survives`).
4. **Copying an image or files on the PC while watching.** No push, no error (Task 1, `test_non_text_change_is_not_pushed`).
5. **Wi-Fi drops with the tab open.** The server ends that socket's watch; the phone re-sends `watch on` when `connected` goes back to true (Task 2 `test_disconnect_drops_the_sessions_watch`; Task 5 reconnect test).

---

# Server

### Task 1: `server/clipboard.py` — worker, watcher, frame fitting

**Files:**
- Create: `windows_server/server/clipboard.py`
- Create: `windows_server/tests/test_clipboard.py`
- Modify: `windows_server/build.spec` (add `"win32clipboard"` to `hiddenimports`)

**Interfaces:**
- Produces:
  - `CLIPBOARD_MAX_FRAME = 65_536`, `POLL_INTERVAL = 0.5`
  - `class ClipboardBusy(Exception)`
  - `_read_text() -> str | None` (None when there is no `CF_UNICODETEXT`), `_write_text(text: str) -> None`, `_sequence() -> int`: the only OS calls; tests monkeypatch them on the module.
  - `fit_text(text: str, max_frame: int = CLIPBOARD_MAX_FRAME) -> tuple[str, bool]`: the longest prefix `p` with `len(json.dumps({"type": "clipboard", "text": p, "truncated": True}).encode()) <= max_frame`, and whether it was cut.
  - `to_windows(text) -> str` (lone `\n` → `\r\n`, existing `\r\n` untouched), `from_windows(text) -> str` (`\r\n` → `\n`).
  - `class ClipboardService(start_thread: bool = True)` with `get(session)`, `set(text: str)`, `watch(session, on: bool)`, `drop(session)`, `shutdown()`; test hooks `run_pending() -> None` (runs queued jobs on the calling thread) and `poll() -> None` (one watcher step). `session` is anything with `.send(dict)`.

- [ ] **Step 1: Write the failing tests** in `tests/test_clipboard.py`. A `fake_os` fixture monkeypatches the three OS functions onto a small object (`text`, `seq`, `writes`, `busy` flag; `_write_text` appends to `writes`, sets `text` and bumps `seq`; `_read_text` raises `ClipboardBusy` while `busy`). `svc = ClipboardService(start_thread=False)`; `RecordingSession` appends sent dicts to `.sent`.

```python
def test_get_replies_with_the_pc_text(svc, fake_os):
    fake_os.text = "a\r\nb"
    s = RecordingSession(); svc.get(s); svc.run_pending()
    assert s.sent == [{"type": "clipboard", "text": "a\nb", "truncated": False}]

def test_get_with_no_text_replies_empty(svc, fake_os):          # fake_os.text = None
    ... assert s.sent == [{"type": "clipboard", "text": "", "truncated": False}]

def test_set_writes_windows_line_ends(svc, fake_os):
    svc.set("a\nb"); svc.run_pending()
    assert fake_os.writes == ["a\r\nb"]

def test_first_watcher_is_not_sent_the_existing_clipboard(svc, fake_os):
    fake_os.text, fake_os.seq = "old", 7
    s = RecordingSession(); svc.watch(s, True); svc.run_pending(); svc.poll()
    assert s.sent == []

def test_change_reaches_every_watcher_once(svc, fake_os):
    a, b = RecordingSession(), RecordingSession()
    svc.watch(a, True); svc.watch(b, True); svc.run_pending()
    fake_os.text, fake_os.seq = "new", fake_os.seq + 1
    svc.poll(); svc.poll()
    assert a.sent == b.sent == [{"type": "clipboard", "text": "new", "truncated": False}]

def test_set_is_not_echoed_to_watchers(svc, fake_os):
    s = RecordingSession(); svc.watch(s, True); svc.set("from phone"); svc.run_pending(); svc.poll()
    assert s.sent == []

def test_non_text_change_is_not_pushed(svc, fake_os):          # text=None, seq bumped → no send
def test_watch_off_and_drop_stop_pushes(svc, fake_os):         # two sessions, one off, one dropped → neither gets the change
def test_busy_clipboard_replies_empty_and_worker_survives(svc, fake_os):
    # busy → get replies {"text": "", "truncated": False}; then busy=False, seq bumped → poll pushes
def test_poll_failure_is_logged_once(svc, fake_os, caplog):    # 3 busy polls → 1 warning record
def test_logs_never_contain_clipboard_text(svc, fake_os, caplog):  # set("s3cret") + get → "s3cret" not in caplog.text

def test_fit_text_keeps_short_text():           assert fit_text("hi") == ("hi", False)
@pytest.mark.parametrize("ch", ["x", "é", "😀"])
def test_fit_text_caps_the_encoded_frame(ch):
    text, cut = fit_text(ch * 70_000)
    frame = json.dumps({"type": "clipboard", "text": text, "truncated": True}).encode()
    assert cut and len(frame) <= CLIPBOARD_MAX_FRAME
    assert len(json.dumps({"type": "clipboard", "text": text + ch, "truncated": True}).encode()) > CLIPBOARD_MAX_FRAME

def test_threaded_service_answers_get(fake_os):
    # ClipboardService() with a real thread; get(); wait ≤ 2 s for s.sent; shutdown() joins within 2 s
```

- [ ] **Step 2: Run** `cd windows_server && python -m pytest tests/test_clipboard.py -v` — expect `ModuleNotFoundError: server.clipboard`.

- [ ] **Step 3: Implement `server/clipboard.py`.**
  - OS functions: `_open(owner=None)` retries `win32clipboard.OpenClipboard(owner)` 5 × 20 ms, then raises `ClipboardBusy`. `_read_text` returns `None` unless `IsClipboardFormatAvailable(CF_UNICODETEXT)`. `_write_text` creates `win32gui.CreateWindowEx(0, "STATIC", None, 0, 0, 0, 0, 0, win32con.HWND_MESSAGE, 0, 0, None)`, opens with it, `EmptyClipboard` + `SetClipboardText(text, CF_UNICODETEXT)`, closes, then `DestroyWindow` in a `finally` (why: see spec, Server). Always `CloseClipboard` in a `finally`.
  - `fit_text`: return early when the full frame fits; otherwise binary-search the prefix length over `text[:max_frame]` (each character encodes to ≥ 1 byte, so no longer prefix can fit).
  - Service state: `queue.Queue` of `(fn, args)`; `_watchers: set` and `_last_seq` touched **only on the worker** (so `watch`/`drop` are queued jobs too, no lock). Worker loop: `queue.get(timeout=POLL_INTERVAL if self._watchers else None)`; a `None` job is the shutdown sentinel; after each job or timeout, `poll()` if watching. Every job and `poll()` is wrapped so an exception is logged and the loop continues.
  - Baseline: when `watch(s, True)` takes `_watchers` from empty to non-empty, and after every `set`, `_last_seq = _sequence()`.
  - `poll()`: `seq = _sequence()`; equal to `_last_seq` → return; else store it, read, and for non-empty text send `{"type": "clipboard", "text": fitted, "truncated": cut}` to each watcher (log the truncation once with both lengths). On `ClipboardBusy`/`OSError` leave `_last_seq` unchanged so the next poll retries; log a warning only on the first failure in a row.
  - `get(s)`: read; on `ClipboardBusy`/`OSError`/`None` reply `text: ""`.
  - `shutdown()`: put the sentinel, join ≤ 2 s.

- [ ] **Step 4: Run** the tests again — all pass. Then the full suite: `python -m pytest tests/ -q` — still green.

- [ ] **Step 5: Commit**

```bash
git add windows_server/server/clipboard.py windows_server/tests/test_clipboard.py windows_server/build.spec
git commit -m "feat(server): clipboard service with a worker thread and change watcher"
```

### Task 2: Session-aware parser and the three `clipboard_*` packets

**Files:**
- Modify: `windows_server/server/command_parser.py` (constructor, `parse_and_execute`, handlers, docstring)
- Modify: `windows_server/server/ws_server.py` (pass `session`; `session_closed` in `finally`; docstring)
- Modify: `windows_server/tests/fakes.py` (add `FakeClipboard`)
- Test: `windows_server/tests/test_command_parser.py`, `windows_server/tests/test_ws_server.py`

**Interfaces:**
- Consumes: `ClipboardService.get/set/watch/drop` (Task 1).
- Produces:
  - `CommandParser(executor, clipboard=None)`; `parse_and_execute(packet: dict, session=None) -> None`; `session_closed(session) -> None` (never raises).
  - `tests.fakes.FakeClipboard`: records `(name, args)` in `.calls` like `FakeExecutor`; its `get(session)` also calls `session.send({"type": "clipboard", "text": "pc text", "truncated": False})`.
  - `WebSocketServer` is otherwise unchanged; `run_with_server` gains an optional `clipboard=` passed to `CommandParser`.

- [ ] **Step 1: Write the failing tests.**

`test_command_parser.py` (fixture `clip_parser` = `CommandParser(FakeExecutor(), clipboard=FakeClipboard())`, `s = object()`):

```python
def test_clipboard_set_passes_text(clip_parser):
    clip_parser.parse_and_execute({"type": "clipboard_set", "text": "hi"}, s)
    assert clip_parser._clipboard.calls == [("set", ("hi",))]

def test_clipboard_get_passes_the_session(...):     calls == [("get", (s,))]
def test_clipboard_watch_passes_session_and_flag(...): calls == [("watch", (s, True))]

@pytest.mark.parametrize("packet", [
    {"type": "clipboard_set", "text": 5}, {"type": "clipboard_set"},
    {"type": "clipboard_watch", "on": "true"}, {"type": "clipboard_watch", "on": 1},
])
def test_bad_clipboard_packets_are_dropped(clip_parser, packet): calls == []

def test_clipboard_packets_without_a_session_are_dropped(clip_parser):   # session=None → calls == []
def test_clipboard_packets_without_a_service_are_dropped():              # CommandParser(FakeExecutor()) → no raise
def test_session_closed_drops_the_watch(clip_parser):                     # calls == [("drop", (s,))]
def test_session_closed_survives_a_failing_service():                     # clipboard whose drop raises → no raise
```

`test_ws_server.py`:

```python
def test_clipboard_get_reply_reaches_the_phone(auth):
    # run_with_server(..., clipboard=FakeClipboard()); pair; send clipboard_get;
    # recv_json(ws) == {"type": "clipboard", "text": "pc text", "truncated": False}

def test_disconnect_drops_the_sessions_watch(auth):
    # pair; send clipboard_watch on; close; wait_until a ("drop", (session,)) call exists,
    # and its session is the same object the watch call received
```

- [ ] **Step 2: Run** `python -m pytest tests/test_command_parser.py tests/test_ws_server.py -v` — the new tests fail (`TypeError: unexpected keyword argument 'clipboard'`).

- [ ] **Step 3: Implement.** Handlers take `(p, session)`; existing handlers ignore `session`, so change the `_handlers` type to `Callable[[dict, object], None]` and give the old ones a `_session=None` parameter — or keep `_handlers` as is and route the three clipboard types through a second dict `_session_handlers`; the second is the smaller diff, use it. Missing service or session → `self._log.warning(...)` and return. Log packets by type only (never `%r` of a `clipboard_set`, it holds the text). In `ws_server._handle_connection`: `self._parser.parse_and_execute(packet, session)`, and in `finally`, before the authenticated branch, `self._parser.session_closed(session)`. Add the protocol lines (spec, Protocol) to both docstrings, including the S→C frame.

- [ ] **Step 4: Run** the two files, then the full suite — all green.

- [ ] **Step 5: Commit**

```bash
git add windows_server/server/command_parser.py windows_server/server/ws_server.py windows_server/tests/fakes.py windows_server/tests/test_command_parser.py windows_server/tests/test_ws_server.py
git commit -m "feat(server): clipboard_set, clipboard_get and clipboard_watch packets"
```

### Task 3: Wire the service into the GUI controller and headless server

**Files:**
- Modify: `windows_server/gui/controller.py` (`__init__` gains `clipboard_factory`, `start()`, `_teardown()`)
- Modify: `windows_server/main.py` (`_run_server` / `main`)
- Modify: `windows_server/tests/conftest.py` (`make_controller` passes `clipboard_factory`)
- Test: `windows_server/tests/test_controller.py`

**Interfaces:**
- Consumes: `ClipboardService` (Task 1), `CommandParser(executor, clipboard=...)` (Task 2), `FakeClipboard` (Task 2).
- Produces: `ServerController(..., clipboard_factory: Callable[[], object] = ClipboardService)`.

- [ ] **Step 1: Write the failing test** in `test_controller.py`: build with `make_controller`, extended so the fixture records created clipboards (`clipboards=[]` argument, mirroring `executors`); `start_running`; `c.stop()`; assert `clipboards[0].calls[-1] == ("shutdown", ())`. Second test: a restart builds a fresh clipboard (`len(clipboards) == 2`, first one shut down).

- [ ] **Step 2: Run** `python -m pytest tests/test_controller.py -v` — fails (`unexpected keyword argument 'clipboard_factory'`).

- [ ] **Step 3: Implement.** `start()` builds the clipboard after the executor, inside the existing `try`, and passes it to `CommandParser`; `_teardown()` calls `self._clipboard.shutdown()` in its own `try` after the executor block and clears it with the others. `main.py`: build one `ClipboardService()` in `main()`, pass it through `_run_server`, `shutdown()` in the `finally`.

- [ ] **Step 4: Run** the full suite — green. Smoke the real thing: `python -c "from server.clipboard import ClipboardService, _write_text, _read_text; _write_text('a\r\nb'); print(repr(_read_text()))"` prints `'a\r\nb'` (skip with a note if this shell has no clipboard access: `_sequence()` returns 0 there).

- [ ] **Step 5: Commit**

```bash
git add windows_server/gui/controller.py windows_server/main.py windows_server/tests/conftest.py windows_server/tests/test_controller.py
git commit -m "feat(server): run a clipboard service with each server start"
```

# Client

### Task 4: `TabKind.clipboard`, auto-receive preference, history and frame fitting

**Files:**
- Modify: `flutter_app/lib/models/tab_model.dart`
- Create: `flutter_app/lib/models/clipboard_sync.dart`
- Test: `flutter_app/test/tab_model_test.dart`, create `flutter_app/test/clipboard_sync_test.dart`

**Interfaces:**
- Produces:
  - `TabKind.clipboard` (`label: 'Clipboard'`, `icon: Icons.content_paste`, `movesCursor: false`), last in the enum.
  - `bool TabsController.clipboardAutoReceive` / `void setClipboardAutoReceive(bool on)` — key `clipboard.auto`.
  - `enum ClipSource { phone, pc }`; `@immutable class ClipItem { final String text; final ClipSource source; final bool truncated; }`.
  - `class ClipboardHistory extends ChangeNotifier { List<ClipItem> get items; void add(ClipItem item); void clear(); static const max = 20; }`.
  - `const clipboardMaxFrame = 65536;` and `({String text, bool truncated}) fitClipboardFrame(String text, {int maxFrame = clipboardMaxFrame})` — measures `utf8.encode(jsonEncode({'type': 'clipboard_set', 'text': t}))`.

- [ ] **Step 1: Write the failing tests.**

```dart
// tab_model_test.dart
test('clipboard is a button-only kind', () => expect(TabKind.clipboard.movesCursor, isFalse));
test('auto-receive defaults on, persists, and a non-bool reads as on', ...); // mirror the laserOn tests

// clipboard_sync_test.dart
test('newest first, empty text ignored', ...);                   // add a, b, '' → [b, a]
test('a repeat moves to the top with its new source', ...);      // add a(pc), b, a(phone) → [a(phone), b]
test('keeps at most 20', ...);                                   // add 25 → length 20, first is #24
test('clear empties and notifies', ...);
test('short text is not cut', () => expect(fitClipboardFrame('hi'), (text: 'hi', truncated: false)));
for (final ch in ['x', 'é', '😀']) {
  test('frame for "$ch" × 70 000 fits and is cut on a code point', () {
    final r = fitClipboardFrame(ch * 70000);
    final bytes = utf8.encode(jsonEncode({'type': 'clipboard_set', 'text': r.text})).length;
    expect(r.truncated, isTrue);
    expect(bytes, lessThanOrEqualTo(clipboardMaxFrame));
    expect(r.text.runes.every((c) => c == ch.runes.single), isTrue); // no split surrogate
  });
}
```

- [ ] **Step 2: Run** `cd flutter_app && flutter test test/tab_model_test.dart test/clipboard_sync_test.dart` — fails to compile.

- [ ] **Step 3: Implement.** `fitClipboardFrame` returns early when the whole frame fits, else binary-searches the rune count over `text.runes.take(maxFrame)` and rebuilds with `String.fromCharCodes`. Adding the enum value makes `home_shell.dart`'s `switch` non-exhaustive: add a temporary `TabKind.clipboard => const SizedBox.expand()` arm here so the app compiles; Task 6 replaces it.

- [ ] **Step 4: Run** the two files, then `flutter analyze` — clean.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/models/tab_model.dart flutter_app/lib/models/clipboard_sync.dart flutter_app/lib/screens/home_shell.dart flutter_app/test/tab_model_test.dart flutter_app/test/clipboard_sync_test.dart
git commit -m "feat(app): clipboard tab kind, auto-receive preference and history"
```

### Task 5: `ClipboardBody`

**Files:**
- Create: `flutter_app/lib/widgets/clipboard_body.dart`
- Create: `flutter_app/test/clipboard_body_test.dart`

**Interfaces:**
- Consumes: Task 4's `ClipboardHistory`, `ClipItem`, `ClipSource`, `fitClipboardFrame`, `TabsController.clipboardAutoReceive`.
- Produces:

```dart
class ClipboardBody extends StatefulWidget {
  const ClipboardBody({super.key, required this.send, required this.connected,
      required this.messages, required this.tabs, required this.history,
      this.readClipboard = _readSystemClipboard, this.writeClipboard = _writeSystemClipboard});
  final void Function(Map<String, dynamic> packet) send;
  final bool connected;
  final Stream<Map<String, dynamic>> messages;
  final TabsController tabs;
  final ClipboardHistory history;
  final Future<String?> Function() readClipboard;      // Clipboard.getData(Clipboard.kTextPlain)?.text
  final Future<void> Function(String text) writeClipboard;
}
```

Widget keys the tests use: `clipboard.send`, `clipboard.get`, `clipboard.auto` (the `Switch`), `clipboard.clear`, `clipboard.item.<index>` (tap = copy to phone), `clipboard.resend.<index>`.

Snackbar copy (exact): `Sent to PC`, `Sent to PC (cut to 64 KB)`, `Phone clipboard is empty`, `Copied from PC`, `Copied from PC (cut to 64 KB)`, `PC clipboard has no text`, `Copied to phone`.

- [ ] **Step 1: Write the failing tests** (harness like `presentation_body_test.dart`: `sent` list, a `StreamController<Map<String, dynamic>>.broadcast()` for `messages`, `phoneClip` string variable behind the injected read/write):

```dart
testWidgets('watch on at mount when auto-receive is on, off at dispose', ...);
  // sent == [{'type':'clipboard_watch','on':true}] then after unmount the last is on:false
testWidgets('no watch on at mount when auto-receive is off', ...);   // prefs {'clipboard.auto': false}
testWidgets('re-sends watch on when connected goes false → true', ...);
testWidgets('switch off sends watch off and persists', ...);
testWidgets('Send reads the phone clipboard and sends it', ...);
  // phoneClip = 'hello'; tap send → sent has {'type':'clipboard_set','text':'hello'}; history[0] is phone; 'Sent to PC'
testWidgets('Send with an empty phone clipboard sends nothing', ...);  // 'Phone clipboard is empty'
testWidgets('Get sends clipboard_get', ...);
testWidgets('incoming text goes to the phone clipboard and history', ...);
  // add {'type':'clipboard','text':'pc','truncated':false} → phoneClip == 'pc'; items[0].source == pc; 'Copied from PC'
testWidgets('incoming empty text only shows a message', ...);         // phoneClip unchanged, history empty
testWidgets('frames of other types and non-string text are ignored', ...);
testWidgets('tap a history item copies it; resend sends it', ...);
testWidgets('buttons are disabled while disconnected', ...);          // tap send/get → sent has no clipboard_set/get
testWidgets('history survives a remount', ...);                        // same ClipboardHistory, new body → item still listed
```

- [ ] **Step 2: Run** `flutter test test/clipboard_body_test.dart` — fails to compile.

- [ ] **Step 3: Implement.** Lifecycle exactly as `PresentationBody`'s laser (`initState` / `didUpdateWidget` / `dispose`). Cancel the `messages` subscription in `dispose` before sending `watch off`. Every `await` of the injected clipboard functions is followed by `if (!mounted) return;`. Layout: a row (column in landscape, the `OrientationBuilder` pattern) with two big `FilledButton`s, a `SwitchListTile` "Auto-receive from PC", a header row "History" + Clear, then a `ListView` of items (2-line ellipsised text, leading `Icons.smartphone`/`Icons.computer`, a ✂ marker when truncated, trailing `IconButton(Icons.upload)` for resend). Styling from `theme.dart`.

- [ ] **Step 4: Run** the file — all pass; `flutter analyze` clean.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/widgets/clipboard_body.dart flutter_app/test/clipboard_body_test.dart
git commit -m "feat(app): Clipboard tab body with send, get, auto-receive and history"
```

### Task 6: Host the tab in `HomeShell`; protocol docs

**Files:**
- Modify: `flutter_app/lib/screens/home_shell.dart` (own a `ClipboardHistory`, replace the placeholder arm)
- Modify: `flutter_app/lib/services/websocket_service.dart` (protocol doc comment)
- Test: `flutter_app/test/home_shell_test.dart`
- Also (not committed, Global Constraints): `CLAUDE.md` (protocol block; client structure gains the Clipboard tab; threading model gains the clipboard worker), `README.md` (feature list).

**Interfaces:**
- Consumes: `ClipboardBody` (Task 5), `WebSocketService.messages`.

- [ ] **Step 1: Write the failing test** in `home_shell_test.dart`: with prefs `{'tabs.open': ['clipboard'], 'tabs.active': 'clipboard'}`, the shell shows `find.byType(ClipboardBody)` and no `Icons.tune`.

- [ ] **Step 2: Run** `flutter test test/home_shell_test.dart` — fails (placeholder arm).

- [ ] **Step 3: Implement.** `final _clipHistory = ClipboardHistory();` in `_HomeShellState`, disposed in `dispose`; the arm passes `send: _send, connected: _connected, messages: widget.wsService.messages, tabs: _tabs, history: _clipHistory` with `ValueKey(TabKind.clipboard)`. Add the four clipboard lines and the S→C `clipboard` frame to the `websocket_service.dart` doc comment. Update `CLAUDE.md` and `README.md`.

- [ ] **Step 4: Run** `flutter analyze && flutter test` — only `widget_test.dart` fails.

- [ ] **Step 5: Commit**

```bash
git add flutter_app/lib/screens/home_shell.dart flutter_app/lib/services/websocket_service.dart flutter_app/test/home_shell_test.dart
git commit -m "feat(app): host the Clipboard tab in HomeShell"
```

### Task 7: Full verification and hardware check

- [ ] `cd windows_server && python -m pytest tests/ -v` — all green.
- [ ] `cd flutter_app && flutter analyze && flutter test` — only `widget_test.dart` fails.
- [ ] Manual, real phone + PC (`python main_gui.py`, `flutter run`), the spec's Manual list: Notepad copy → phone within a second; Send keeps line breaks and doesn't bounce back; a 1 MB copy arrives cut; an image copy pushes nothing; leaving the tab stops polling; Wi-Fi drop then reconnect resumes auto-receive.
