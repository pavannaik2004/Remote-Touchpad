# Phase 6: Send file to PC tab

Amends **Phase 6** of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`; where they
disagree, this wins. Builds on Phases 1–5 (merged on `main`).

## Context

The roadmap gives the protocol, the save folder, sanitisation and the limits. It leaves open where a
transfer lives on the phone (only the active tab body exists, so a transfer owned by the tab would
die on every tab switch, and opening the system file picker hides the app, which also disposes the
body), how disk writes stay off the asyncio loop, what each error looks like on the wire, and what
the PC shows when a file lands. This note settles those.

**Intent.** The user expects this to be the least-used tab and mostly for ordinary files: photos,
PDFs, documents. Big files are rare. So it should be simple and safe, not fast. Pick files, and they
appear in `Downloads\RemoteTouchpad` on the PC, while the touchpad keeps working.

## Goals / non-goals / anti-goals

**Goals**
- New `TabKind.sendFile` ("Send file", button-only: no ⚙).
- Multi-select picker; files send one at a time; a list with per-file progress, cancel, status
  ("Saved on PC as …", or why it failed), and "Clear finished".
- A transfer keeps going when the user switches tabs or opens the picker again.
- The PC logs each received file and shows a tray notification. Clicking it opens the folder with
  the file selected.

**Non-goals**: resume after a drop; speed tuning (binary frames, bigger windows); sending while the
app is in the background or closed; Android's Share menu as an entry point; PC → phone files.

**Anti-goals**
- A disk write on the asyncio loop, which would stall input.
- A file written outside the save folder, or overwriting an existing file.
- A half-written file left with its real name. Partials are always `.part` and deleted on
  cancel, error, disconnect or server stop.
- A frame over 65 536 bytes.
- The parser raising.
- A whole file held in phone memory.

## Approaches considered

1. **Chunks as base64 JSON over the existing socket, ack window of 4** (roadmap). Reuses pairing,
   the session, and the "server never blocks" pattern. Costs 33 % encoding overhead and up to
   ~128 KB queued ahead of touchpad packets while sending. **Chosen**: for ordinary files neither
   matters.
2. **Binary WebSocket frames with a small header.** No base64 overhead, but the server currently
   decodes every frame as text, and the protocol has been JSON-only throughout. That's only worth
   doing for big files, which are rare.
3. **A separate HTTP upload connection.** Fastest, and keeps touchpad packets clear. Needs its own
   auth (token reuse, replay protection) and a second server. Far too much for a rarely used tab.

## Protocol (after `auth_ok`)

```
C→S {"type":"file_start","id":<str>,"name":<str>,"size":<int>}
C→S {"type":"file_chunk","id":<str>,"seq":<int>,"data":<base64>}
C→S {"type":"file_end","id":<str>}
C→S {"type":"file_cancel","id":<str>}
S→C {"type":"file_ack","id":<str>,"seq":<int>}
S→C {"type":"file_saved","id":<str>,"name":<str>,"path":<str>}
S→C {"type":"file_error","id":<str>,"reason":<str>}
```

- `id`: a string of 1–64 characters, chosen by the phone (16 random hex). Each socket has its own
  ids.
- `size`: a JSON int (not a bool), from 0 to 2 GiB (2 147 483 648) inclusive. `seq` counts
  0, 1, 2, … with no gaps. `data` holds at most 32 768 raw bytes (43 692 base64 characters), so a
  chunk frame stays near 44 KB, under `max_size`.
- The phone sends `file_start` and then chunks right away. It keeps **at most 4 unacked chunks**
  in flight. The PC acks a chunk only **after it is written to disk**, so the ack window also
  throttles to disk speed.
- `file_end` → the PC checks that bytes received == `size`, renames the `.part`, and answers
  `file_saved` with the final file name (after any ` (1)` suffix) and its full path.
- `file_cancel` → the PC deletes the `.part`. There is no reply.
- `file_error.reason` is one of:
  - `bad_request`: malformed start, duplicate id, or bad base64.
  - `too_large`: `size` over 2 GiB.
  - `no_space`: free space is under `size` + 64 MB.
  - `busy`: 4 transfers already open on this socket.
  - `bad_sequence`
  - `size_mismatch`: more bytes than `size`, or fewer at `end`.
  - `write_failed`: an OS error on create, write or rename.

  After an error the transfer is gone and its `.part` deleted. Later frames for that id are
  dropped silently (debug log), so 4 in-flight chunks don't trigger 4 replies.
- Any frame whose fields have the wrong type is logged and dropped (`CommandParser` never raises).
  A `file_start` with a bad `name`/`size` answers `file_error bad_request` when `id` is a valid
  string, so the phone isn't left waiting.
- Update the protocol block in all three places (`ws_server.py`, `command_parser.py`,
  `websocket_service.dart`), plus CLAUDE.md and README.md.

## Server (`windows_server/`)

**`server/file_receiver.py`** (new) mirrors `server/clipboard.py`'s structure.

- **Threading.** `FileReceiver(dest_dir=None, on_saved=None, start_thread=True)` runs **one daemon
  worker thread and a job queue**.
  - `start(session, id, name, size)`, `chunk(session, id, seq, data)`, `end(session, id)`,
    `cancel(session, id)`, `drop(session)` only enqueue.
  - base64 decoding and every file operation run on the worker.
  - `shutdown()` stops the worker and deletes every open `.part`.
  - `start_thread=False` + `run_pending()` drives it in tests.
  - Transfers are keyed by `(session, id)` and touched only on the worker, so they need no lock.
- **Save folder.** The Windows Downloads known folder (`SHGetKnownFolderPath(FOLDERID_Downloads)`,
  so a relocated Downloads is honoured; fallback `~/Downloads`), plus `RemoteTouchpad`. It is
  created on the first file. Tests pass `dest_dir=tmp_path`.
- **Partials.** Each transfer writes to `~<16 hex>.rtp.part` in the save folder, the same volume, so
  the final rename is a plain rename. At construction the receiver deletes leftover `*.rtp.part`
  files from a crash, if the folder exists.
- **`sanitize_filename(name) -> str`** (pure, module-level):
  - Keep only the part after the last `/` or `\`.
  - Remove control characters and `<>:"/\|?*`.
  - Strip leading spaces and trailing spaces and dots.
  - If the part before the first dot is a reserved device name (`CON`, `PRN`, `AUX`, `NUL`,
    `COM1`–`COM9`, `LPT1`–`LPT9`, case-insensitive), prefix it with `_`.
  - An empty name, or `.`/`..`, becomes `file`.
  - Cap the length at 180 UTF-16 units, keeping an extension of up to 16 characters. This leaves
    room for the folder path and a ` (n)` suffix under `MAX_PATH`.
- **Final name.** Chosen at `end`: the sanitised name, else `name (1).ext`, `(2)`, … Use
  `os.rename`, retrying with the next suffix on `FileExistsError`, so an existing file is never
  overwritten even in a race.
- **Disconnect.** `CommandParser.session_closed(session)`, already called by `ws_server` for every
  closing socket, also calls `files.drop(session)`, which deletes that socket's partials. This is
  per socket, like the clipboard watch. (The roadmap said `on_client_disconnected`, but that is
  per device and skipped on reconnect, so it would leak a stale socket's partial.)
- **`on_saved(name, path, size, device_name)`** is called on the worker after a successful rename.
  Logs give name and size only; nothing logs file content.

**`server/command_parser.py`**:
- `CommandParser(executor, clipboard=None, files=None)`.
- Four `_session_handlers` entries validate field types and call the receiver.
- `file_chunk` checks that `data` is a `str` of at most 43 692 characters.
- A missing receiver or session logs and drops.
- `session_closed` calls both `clipboard.drop` and `files.drop`, each in its own `try`.

**Wiring.**
- `ServerController(..., file_receiver_factory=FileReceiver)` builds one per start and passes
  `on_saved` as a private queued signal → public `file_received(str name, str path)`. It calls
  `shutdown()` in `_teardown()`.
- `tests/fakes.py` gains `FakeFileReceiver`, and `conftest.py` passes it.
- Headless `main.py` builds one too, with logging only.
- `AppShell` shows the tray notification "File received" / "photo.jpg (2.3 MB)". On
  `tray.messageClicked` it runs `explorer /select,<path>`, but only if the last message shown was a
  file notification. The path is cleared when another notification is shown.

## Client (`flutter_app/lib/`)

- **Dependencies.** `file_picker: ^13.4.1` (Flutter ≥ 3.38; the repo is on 3.41), plus
  `fake_async` as a dev dependency for timer tests.
- **`models/tab_model.dart`**: `sendFile(label: 'Send file', icon: Icons.upload_file,
  movesCursor: false)`, appended to the enum. It is a persisted name, so never rename it.
- **`services/file_sender.dart`** (new, pure Dart + `ChangeNotifier`, no Flutter widgets):
  - **Constructor.** `FileSender({required send, required messages, required connection,
    required bool connected, ackTimeout = 15 s, window = 4, chunkSize = 32768, newId})`.
  - **API.** `enqueue(List<OutgoingFile>)` (`OutgoingFile{name, size, Stream<List<int>>
    Function() open}`), `cancel(id)`, `clearFinished()`, `transfers`, `dispose()`.
  - **State.** `FileTransfer{id, name, size, ackedBytes, state, error, savedName}`. The states are
    `queued → sending → finishing → saved | failed | cancelled`.
  - **Sending.** One transfer is active at a time. It re-chunks the read stream into 32 768-byte
    chunks and **pauses the stream subscription while 4 chunks are unacked**, so memory stays at a
    few chunks. Progress is driven by acks.
  - **Stream length.** A stream that yields more bytes than `size` fails locally ("File changed
    while sending") with `file_cancel`. One that yields fewer also fails locally.
  - **Disconnect.** When `connection` goes false, the active transfer fails ("Connection lost") and
    its subscription is cancelled; the PC deletes its own partial. Queued files wait, and the next
    one starts when `connection` goes true.
  - **Timeout.** If no ack or `file_saved` arrives for `ackTimeout` while one is owed, it sends
    `file_cancel` and fails with "PC stopped responding".
  - **Replies.** `file_error` maps each reason to a short message; `file_saved` → saved.
  - **Dispose.** `dispose()` cancels the active transfer (sending `file_cancel`).
- **`widgets/send_file_body.dart`** (new):
  - A big "Choose files" button, disabled while disconnected.
  - Below it, the transfer list: name, size, a `LinearProgressIndicator`, a status line, and × for
    queued and sending items.
  - A "Clear finished" action.
  - An empty state saying where files land.
  - It holds no transfer state and calls `onPick()`.
- **`screens/home_shell.dart`**:
  - **Ownership.** It owns the `FileSender`, built in `initState` from `wsService.sendJson`,
    `messages` and `connectionState`, and disposes it.
  - **Picker.** It also owns the picker call: `_pickFiles()` awaits
    `FilePicker.platform.pickFiles(allowMultiple: true, withReadStream: true)` and enqueues the
    result. This must not live in the body, because the picker hides the app, which disposes the
    body before the result returns. The picker is injectable for tests.
  - **Temp files.** When the queue drains (nothing queued, sending or finishing), it calls
    `FilePicker.platform.clearTemporaryFiles()`, because on Android the picker may copy picked
    files into the app cache.
  - It adds the body arm.

## Calls made by Claude (open to correction)

- Files send one at a time; the server allows up to 4 open per socket (`busy` beyond that) as a guard.
- No resume. A dropped connection fails the active file and the user picks it again; queued files
  wait for the reconnect.
- 15 s ack timeout on the phone.
- `file_saved` carries the final `name` as well as `path`, so the phone can show the renamed file.
- Free-space check of `size` + 64 MB at `start`; `busy` added to the reasons.
- Leftover `.rtp.part` files are swept when the receiver starts.
- Partials are cleaned up through `session_closed` (per socket), not `on_client_disconnected`.
- Clicking the tray notification opens Explorer with the file selected.
- The picker call lives in `HomeShell`, not the body.

## Verification

- `cd windows_server && python -m pytest tests/ -v` green. A new `test_file_receiver.py` (with
  `tmp_path` and `start_thread=False`) covers:
  - Sanitising: `../../x.txt`, `..\\..\\x`, `CON.txt`, `nul`, `a<b>.txt`, trailing dots and
    spaces, empty, unicode and emoji kept, length cap keeping the extension.
  - Assembly: chunks → identical bytes, an ack per chunk, and `file_saved` with name and path.
  - Collision suffixes, and no `.part` left behind.
  - Errors: `bad_sequence`, too many bytes, too few at end, bad base64, `too_large`, `no_space`
    (disk usage monkeypatched), duplicate id, `busy`, and frames after an error dropped with no
    reply.
  - Cleanup: cancel, drop and shutdown delete partials; a leftover `.rtp.part` is swept at start.
  - A write failure gives `write_failed`, and the worker keeps going.

  Extended `test_command_parser.py` (field validation, routing, `session_closed` drops both),
  `test_ws_server.py` (a real socket round-trip: start, chunk, end → ack + saved), and
  `test_controller.py` (receiver shut down on stop, `file_received` emitted).
- `cd flutter_app && flutter analyze && flutter test`: only the known `widget_test.dart` failure.
  - New `file_sender_test.dart` (fake streams, `fake_async`): chunking sizes and base64, never more
    than 4 unacked, pause/resume of the source stream, one file at a time, saved/error/cancel
    paths, disconnect fails the active one and resumes the queue on reconnect, ack timeout, and a
    source longer or shorter than `size`.
  - New `send_file_body_test.dart`: button disabled while disconnected, rows reflect states,
    × cancels.
  - `tab_model_test` and `home_shell_test` updated for the new kind.
- **Manual**:
  - Send three photos and a PDF. They arrive byte-identical (compare hashes), each gets a tray
    notification, and clicking one opens Explorer on the file.
  - Send the same photo twice. The second arrives as `photo (1).jpg`.
  - Switch to Touchpad mid-transfer. The transfer continues, and the cursor stays usable.
  - Turn off Wi-Fi mid-transfer. That file fails, no `.part` is left on the PC after the old socket
    closes, and the queue resumes after reconnect.
  - Cancel mid-transfer. The `.part` disappears.
  - Send one ~200 MB video to see it complete (slow is fine).
