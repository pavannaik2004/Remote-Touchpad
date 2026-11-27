# Phase 5: Clipboard sync tab

Amends **Phase 5** of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`; where they
disagree, this wins. Builds on Phases 1–4 (merged on `main`).

## Context

The roadmap gives the protocol and the tab's controls. It leaves open how a packet handler replies to
the phone (`CommandParser.parse_and_execute(packet)` has no session), how clipboard calls avoid
blocking the event loop, what happens when the phone's own copy comes back through the watcher, and
how a large or non-ASCII clipboard fits the 64 KB frame limit. This note settles those.

Intended outcome: copy on the PC, and the text is on the phone. Tap a button and the phone's clipboard
is on the PC. A clipboard never stalls input, never loops between the two devices, and never pushes
a frame the receiver would reject.

## Goals / non-goals / anti-goals

**Goals**
- New `TabKind.clipboard` ("Clipboard", button-only: no ⚙).
- "Send to PC" (phone clipboard → PC), "Get from PC" (PC clipboard → phone), an "Auto-receive from
  PC" switch, and a history of the last 20 items: tap to copy to the phone, ↑ to resend to the PC.
- PC changes reach the phone within ~0.5 s while the tab is open with auto-receive on.

**Non-goals**: images, files, rich text (text only); phone → PC auto-sync (Android 10+ only allows
clipboard reads in the foreground, so phone → PC stays button-driven); history surviving a
disconnect or app restart.

**Anti-goals**: a clipboard call on the asyncio loop (input would stall); the phone's own text
echoed back as a "new" PC copy; a frame over 64 KB (the server closes the socket with 1009); the
watcher running with no one watching; clipboard text written to the log; the parser raising.

## Protocol (after `auth_ok`)

```
C→S {"type":"clipboard_set","text":<str>}      // phone → PC clipboard
C→S {"type":"clipboard_get"}                    // ask for the PC clipboard
C→S {"type":"clipboard_watch","on":<bool>}      // strictly a JSON bool; per session
S→C {"type":"clipboard","text":<str>,"truncated":<bool>}
```

- `clipboard` answers a `clipboard_get` and is also pushed to every watching session when the PC
  clipboard changes. A `get` with no text on the PC (empty, an image, or the clipboard stayed busy)
  answers `text:""`; a watch push is never empty.
- Text is sent with `\n` line ends; the server writes `\r\n` to Windows and converts back on read.
- Both sides cap the **encoded frame** at 65 536 bytes (the server's `max_size`), truncating the text
  on a code-point boundary. `truncated` tells the phone. The cap is on bytes, not characters,
  because `json.dumps` turns each non-ASCII character into a 6-byte `\uXXXX` (12 for an emoji).
- Update the protocol block in all three places (`ws_server.py`, `command_parser.py`,
  `websocket_service.dart`), plus CLAUDE.md and README.md.

## Server (`windows_server/`)

**`server/clipboard.py`** (new)
- OS calls in three module-level functions that tests monkeypatch: `_read_text() -> str | None`,
  `_write_text(text) -> None`, `_sequence() -> int` (`GetClipboardSequenceNumber`). Opening retries
  a busy clipboard 5 × 20 ms, then raises `ClipboardBusy`.
- `_write_text` owns the clipboard through a message-only `STATIC` window created for that one write
  and destroyed right after (a NULL owner can make `SetClipboardData` fail; a long-lived window on a
  thread that pumps no messages would hang other apps' `EmptyClipboard`, which sends
  `WM_DESTROYCLIPBOARD` to the owner). Reads open with no owner.
- `ClipboardService`: **one daemon worker thread** and a job queue. `get(session)`, `set(text)`,
  `watch(session, on)`, `drop(session)` only enqueue, so the event loop never waits on the clipboard;
  one thread also means our own calls never contend for `OpenClipboard`. (This replaces the roadmap's
  `run_in_executor`: same non-blocking result, plus serialisation.)
- The worker blocks on the queue while nobody watches, and polls `_sequence()` every 0.5 s while
  someone does. On a change it reads the text and pushes it to every watcher with `Session.send`.
- **Echo guard:** after a `set`, and when the first watcher arrives, the worker records the current
  sequence number as seen, so the phone's own text and the clipboard that was already there are not
  pushed.
- Failures are logged (poll failures once until a poll succeeds) and never kill the worker.
  Logs give lengths, never content.
- `shutdown()` stops the worker; `start_thread=False` builds a service with no thread, and
  `run_pending()` / `poll()` drive it one step at a time in tests (the `ActionExecutor(start_loop=
  False)` pattern).

**`server/command_parser.py`**: `CommandParser(executor, clipboard=None)`;
`parse_and_execute(packet, session=None)`. Three handlers validate and call the service; a missing
service or session logs and drops. `session_closed(session)` calls `clipboard.drop(session)`.

**`server/ws_server.py`** passes the session to `parse_and_execute` and calls
`parser.session_closed(session)` in the connection's `finally`, for every session — watching is
per socket, so it ends with that socket, even when the phone has already reconnected.

**Wiring**: `ServerController(..., clipboard_factory=ClipboardService)` builds one per start and
calls `shutdown()` in `_teardown()`; `tests/conftest.py` passes a `FakeClipboard`. Headless
`main.py` builds one too. `build.spec` gains the `win32clipboard` hidden import.

## Client (`flutter_app/lib/`)

- **`models/tab_model.dart`**: `clipboard(label: 'Clipboard', icon: Icons.content_paste,
  movesCursor: false)`, appended to the enum. `TabsController.clipboardAutoReceive`
  (`clipboard.auto`, default **on**, non-bool reads as on), mirroring `laserOn`.
- **`models/clipboard_sync.dart`** (new, pure Dart): `ClipboardHistory` (`ChangeNotifier`, newest
  first, max 20, empty text ignored, a repeat moves to the top) and `fitClipboardFrame(type, text)`
  returning the text that fits 65 536 encoded bytes and whether it was cut.
- **`widgets/clipboard_body.dart`** (new): two big buttons, the switch, the history list and a Clear
  action. Watch lifecycle copies `PresentationBody`'s laser: `watch on` at mount and on reconnect if
  the switch is on, `watch off` in `dispose` and when the switch goes off. It listens to
  `WebSocketService.messages` for `clipboard` frames, writes non-empty text to the phone clipboard,
  adds it to history and shows a snackbar. The buttons are disabled while disconnected, because a
  dropped packet would otherwise show "Sent". Phone-clipboard access is injectable for tests.
- **`screens/home_shell.dart`**: owns the `ClipboardHistory`, so it survives tab switches (the body
  is disposed on every switch), and adds the body arm.

## Calls made by Claude (open to correction)

- History lives in memory for the connection, never in shared_preferences: clipboards carry
  passwords and one-time codes.
- Auto-receive defaults to on: opening the Clipboard tab is already the opt-in.
- Single worker thread + queue instead of `run_in_executor`.
- `truncated` added to the `clipboard` frame so the phone can say so.
- An empty `get` reply is `text:""` rather than a separate error frame.
- Buttons are disabled while disconnected.

## Verification

- `cd windows_server && python -m pytest tests/ -v` green. New `test_clipboard.py` (OS functions
  monkeypatched): get replies with text and empty; set converts line ends and is not echoed back;
  first watcher baselines and is not sent the existing clipboard; a change reaches every watcher
  once; non-text change not pushed; drop and watch-off stop pushes; busy clipboard → empty reply and
  the worker keeps going; frame fitting for ASCII, `é` and emoji. Extended `test_command_parser.py`
  and `test_ws_server.py` (session passed through; drop on disconnect), `test_controller.py`
  (shutdown on stop).
- `cd flutter_app && flutter analyze && flutter test`: only the known `widget_test.dart` failure.
- **Manual**: copy in Notepad → phone has it within a second; Send from phone → paste in Notepad
  keeps line breaks and does not bounce back into the history as a PC item; copy a 1 MB log → phone
  gets a truncated item; copy an image → nothing pushed; switch tabs → PC stops polling (log shows
  watch off); Wi-Fi drop with the tab open → auto-receive works again after reconnect.
