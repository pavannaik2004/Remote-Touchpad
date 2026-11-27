# Phase 6: Send file to PC tab — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Send-file tab on the phone that streams picked files to `Downloads\RemoteTouchpad` on the PC in acked 32 KB chunks over the existing socket, without blocking input, overwriting files, or leaving partials.

**Architecture:**
- **PC.** A new `server/file_receiver.py` does all decoding and file I/O on one worker thread behind a job queue, the same structure as `server/clipboard.py`. `CommandParser` routes the four `file_*` packets through its `_session_handlers` table, and `session_closed` drops that socket's partials.
- **Phone.** A pure-Dart `FileSender`, owned by `HomeShell` so a transfer outlives tab switches and the picker, runs a 4-chunk ack window. `SendFileBody` only draws it.

**Tech Stack:** Python 3.12, pytest, PySide6/pytest-qt; Flutter 3.41/Dart, `file_picker` ^13.4.1, `fake_async`, flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-27-phase6-send-file-design.md` (amends Phase 6 of `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`).

## Global Constraints

- Branch `feat/phase6-send-file`. Never commit `CLAUDE.md`, `README.md`, `ARCHITECTURE.md`, `docs/superpowers/specs/2026-11-13-tabs-pairing-design.md`, `__pycache__/`, `build/`, `dist/`. `git add` explicit paths only.
- `MAX_FILE_SIZE = 2_147_483_648` (inclusive). `CHUNK_SIZE = 32_768` raw bytes; `MAX_CHUNK_B64 = 43_692` characters. Ack window **4**. `MAX_OPEN_PER_SESSION = 4`. Free-space margin **64 MB** (`64 * 1024 * 1024`). Phone ack timeout **15 s**. `id` is a str of 1–64 characters. Partial suffix `.rtp.part`. Name cap **180** UTF-16 units, extension of up to **16** characters kept.
- `file_error.reason` ∈ `bad_request`, `too_large`, `no_space`, `busy`, `bad_sequence`, `size_mismatch`, `write_failed`.
- `size` and `seq` must be JSON ints, **not bools**. `CommandParser` never raises.
- No file I/O or base64 decoding on the asyncio loop thread. Logs carry names and sizes, never content.
- `TabKind.sendFile` is a persisted name: never rename it.
- Every new packet is documented in all three protocol blocks: `windows_server/server/ws_server.py`, `windows_server/server/command_parser.py`, `flutter_app/lib/services/websocket_service.dart`.
- Server tests: `cd windows_server && python -m pytest tests/ -v`. Client: `cd flutter_app && flutter analyze && flutter test`; only the known `test/widget_test.dart` failure is allowed.

## Review Focus

1. **Two files with the same name** (picked twice, or `IMG_0001.jpg` from two folders). The second is saved as `IMG_0001 (1).jpg`, and the phone shows that name, not the one it sent (Task 1 `test_collision_gets_a_suffix`; Task 4 `saved uses the PC's final name`).
2. **Android content-provider names** such as `primary:DCIM/IMG.jpg` or `msf:1234`. No colon or folder may reach the disk (Task 1 sanitise table).
3. **A file whose size is an exact multiple of 32 KB, and a 0-byte file.** Exactly `size / 32768` chunks are sent with no empty trailing chunk, and an empty file still saves (Task 1 `test_empty_file_saves`; Task 4 `exact multiple sends no empty chunk`).
4. **A Wi-Fi blip.** The phone reconnects and sends again, reusing an id, before the old half-open socket closes. Dropping the old socket must not touch the new socket's transfer (Task 1 `test_drop_only_touches_that_session`).
5. **The picker returns after the body was disposed.** Opening the picker hides the app. The picked files must still be queued (Task 6 `picker result is queued even though the body was disposed`).

---

# Server

### Task 1: `server/file_receiver.py` — sanitising, assembly, errors, cleanup

**Files:**
- Create: `windows_server/server/file_receiver.py`
- Test: `windows_server/tests/test_file_receiver.py`

**Interfaces:**
- Produces:
  - Constants listed in Global Constraints (`MAX_FILE_SIZE`, `CHUNK_SIZE`, `MAX_CHUNK_B64`, `MAX_OPEN_PER_SESSION`, `SPACE_MARGIN`, `PART_SUFFIX = ".rtp.part"`, `MAX_NAME_UNITS = 180`).
  - `sanitize_filename(name: str) -> str`.
  - `format_size(n: int) -> str`: `"0 B"`, `"812 B"`, `"4.0 KB"`, `"2.3 MB"`, `"1.2 GB"` (1024-based, one decimal from KB up).
  - `default_dest_dir() -> str`: the Downloads known folder (ctypes `shell32.SHGetKnownFolderPath`, `FOLDERID_Downloads = {374DE290-123F-4565-9164-39C4925E467B}`, freed with `ole32.CoTaskMemFree`), joined with `RemoteTouchpad`. On any failure it falls back to `~/Downloads/RemoteTouchpad`.
  - `_free_bytes(path: str) -> int`, module-level so tests monkeypatch it: `shutil.disk_usage` of the nearest existing ancestor.
  - `class FileReceiver(dest_dir: str | None = None, on_saved: Callable[[str, str, int, str | None], None] | None = None, start_thread: bool = True)`.
    - Methods: `start(session, file_id: str, name: str, size: int)`, `chunk(session, file_id: str, seq: int, data: str)`, `end(session, file_id: str)`, `cancel(session, file_id: str)`, `drop(session)`, `shutdown()`, and the test hook `run_pending()`.
    - All of them only enqueue, except `shutdown()`, which stops the worker and deletes open partials.
    - `session` is anything with `.send(dict)` and `.device_name`. `on_saved(name, path, size, device_name)` runs on the worker.

- [ ] **Step 1: Write the failing tests.**
  - Fixtures: `rx = FileReceiver(dest_dir=str(tmp_path), start_thread=False)`, and `RecordingSession` (`.sent` list, `.device_name = "Pixel"`).
  - Helper: `b64(b) = base64.b64encode(b).decode()`.
  - Every test calls `rx.run_pending()` before asserting.

```python
@pytest.mark.parametrize("raw, clean", [
    ("photo.jpg", "photo.jpg"), ("../../x.txt", "x.txt"), ("..\\..\\x", "x"),
    ("primary:DCIM/IMG.jpg", "IMG.jpg"), ("msf:1234", "msf1234"),
    ("CON.txt", "_CON.txt"), ("nul", "_nul"), ("com1.tar.gz", "_com1.tar.gz"),
    ("a<b>|?*.txt", "ab.txt"), ("name. . ", "name"), ("", "file"), ("..", "file"),
    ("  lead.txt", "lead.txt"), ("café 😀.png", "café 😀.png"), ("tab\there.txt", "tabhere.txt"),
])
def test_sanitize(raw, clean): assert sanitize_filename(raw) == clean

def test_sanitize_caps_length_and_keeps_extension():
    out = sanitize_filename("a" * 400 + ".jpeg")
    assert out.endswith(".jpeg") and len(out.encode("utf-16-le")) // 2 <= 180

def test_chunks_assemble_into_the_saved_file(rx, s, tmp_path):
    data = os.urandom(70_000)
    rx.start(s, "f1", "v.bin", len(data))
    for i, off in enumerate(range(0, len(data), CHUNK_SIZE)):
        rx.chunk(s, "f1", i, b64(data[off:off + CHUNK_SIZE]))
    rx.end(s, "f1"); rx.run_pending()
    assert (tmp_path / "v.bin").read_bytes() == data
    assert s.sent == [{"type": "file_ack", "id": "f1", "seq": i} for i in range(3)] + [
        {"type": "file_saved", "id": "f1", "name": "v.bin", "path": str(tmp_path / "v.bin")}]
    assert not list(tmp_path.glob("*" + PART_SUFFIX))
```

  - **Saving and naming:**
    - `test_empty_file_saves`: start with size 0 → end → a 0-byte file and `file_saved`.
    - `test_collision_gets_a_suffix`: an existing `a.txt` → saved `a (1).txt`. With `a (1).txt` also present → `a (2).txt`. The original bytes are untouched.
    - `test_on_saved_called`: `on_saved` gets `("v.bin", path, size, "Pixel")`.
  - **Rejections at start:**
    - `test_too_large`: size `MAX_FILE_SIZE + 1` → `file_error too_large`, and no part file. Exactly `MAX_FILE_SIZE` passes start (monkeypatch `_free_bytes` large).
    - `test_no_space`: monkeypatch `_free_bytes` → `size + SPACE_MARGIN - 1` → `no_space`.
    - `test_busy`: a 5th open transfer on one session → `busy`. Another session can still start.
    - `test_duplicate_id_aborts_the_old_transfer`: second `start` with the same id → `bad_request`. The first part file is deleted.
  - **Rejections mid-transfer:**
    - `test_bad_sequence`: seq 0 then seq 2 → `bad_sequence`, part deleted.
    - `test_too_many_bytes`: size 10 and a 20-byte chunk → `size_mismatch`.
    - `test_too_few_bytes_at_end`: size 10 and 5 bytes, then end → `size_mismatch`, and no final file.
    - `test_bad_base64`: `"@@@"` → `bad_request`.
    - `test_frames_after_an_error_get_no_reply`: after `bad_sequence`, two more chunks and an end add nothing to `s.sent`.
  - **Cleanup:**
    - `test_cancel_deletes_the_part`: no reply.
    - `test_drop_only_touches_that_session`: sessions A and B both open id `"f1"`. `drop(A)` deletes only A's part, and B completes and saves.
    - `test_shutdown_deletes_open_parts`
    - `test_leftover_parts_are_swept_on_start`: pre-create `~old.rtp.part` and `keep.txt`, construct the receiver → only `keep.txt` remains.
  - **Write failure:** `test_write_failure_reports_and_worker_survives`: monkeypatch the per-transfer write (`FileReceiver._write`) to raise `OSError` once → `write_failed`. A following transfer saves fine.
  - **Sizes:** `format_size`: 0, 812, 4096, 2_411_724, 1_288_490_189 → as listed in Interfaces.

- [ ] **Step 2: Run, expect failures.** `cd windows_server && python -m pytest tests/test_file_receiver.py -v` → `ModuleNotFoundError: server.file_receiver`.

- [ ] **Step 3: Implement `server/file_receiver.py`.**
  - **Docstring.** Give the module docstring the protocol and threading notes from the spec.
  - **Worker and transfer state.** The worker loop and `run_pending()` copy `ClipboardService`, without polling. Transfers live in `dict[(session, file_id), _Transfer]`, where `_Transfer` holds `part_path`, the open file handle, `size`, `received`, `next_seq` and `name`.
  - **Errors.** Any rejection or `OSError` goes through one `_fail(key, reason)`, which closes the handle, deletes the part (ignoring `OSError`) and sends `file_error`.
  - **Partials.** Part name: `"~" + secrets.token_hex(8) + PART_SUFFIX`.
  - **Final name.** Pick it with an `os.rename` loop over `name`, `stem (1)ext`, …, up to 1000 tries, retrying on `FileExistsError`.
  - **Folder.** Create it with `os.makedirs(exist_ok=True)` at `start`.
  - **Logging.** On save, log `"Received %s (%s) from %s"` with the name, `format_size` and the device name.

- [ ] **Step 4: Run, expect pass.** Same command → all green.

- [ ] **Step 5: Commit.** `git add windows_server/server/file_receiver.py windows_server/tests/test_file_receiver.py && git commit -m "feat(server): file receiver with sanitised names and .part assembly"`

### Task 2: Parser routing and the protocol blocks

**Files:**
- Modify: `windows_server/server/command_parser.py`, `windows_server/server/ws_server.py` (docstrings only), `windows_server/tests/fakes.py`
- Test: `windows_server/tests/test_command_parser.py`, `windows_server/tests/test_ws_server.py`

**Interfaces:**
- Consumes: `FileReceiver` methods from Task 1.
- Produces:
  - `CommandParser(executor, clipboard=None, files=None)`.
  - `tests/fakes.py:FakeFileReceiver(**kwargs)`: records `(name, args)` like `FakeClipboard` and keeps `kwargs["on_saved"]` as `.on_saved`.
  - `run_with_server(auth, body, clipboard=None, files=None, **kwargs)` in `test_ws_server.py`.

- [ ] **Step 1: Write the failing tests** in `test_command_parser.py`, using a `file_parser` fixture: `CommandParser(FakeExecutor(), files=FakeFileReceiver())`.
  - `test_file_packets_route_to_the_receiver`:
    - `start {id:"a",name:"x.jpg",size:5}` → `("start", (s, "a", "x.jpg", 5))`.
    - `chunk {id:"a",seq:0,data:"AAAA"}` → `("chunk", (s, "a", 0, "AAAA"))`.
    - `end` → `("end", (s, "a"))` and `cancel` → `("cancel", (s, "a"))`.
  - Parametrised `test_bad_file_packets_are_dropped` (no receiver call). Cases:
    - id: missing, `""`, 65 chars, `5`.
    - chunk: `seq` `True`, `"0"` or `-1`; `data` `5` or `"A" * 43_693`.
  - `test_bad_file_start_with_a_valid_id_replies_bad_request`:
    - Cases: `size` `True`, `-1`, `"5"`, `1.5`; `name` `5`.
    - Each sends `s.sent == [{"type":"file_error","id":"a","reason":"bad_request"}]`, with no receiver call.
  - `test_file_packets_without_a_receiver_are_dropped`
  - `test_session_closed_drops_clipboard_and_files`: both fakes record `drop`. A raising clipboard `drop` still lets `files.drop` run.
- [ ] **Step 2: Write the failing round-trip test** in `test_ws_server.py`, `test_file_round_trip_saves_the_file`:
  - Use a real `FileReceiver(dest_dir=str(tmp_path))` with its thread.
  - Pair, then send start, two chunks and end for 40 000 random bytes.
  - Expect `file_ack` 0, `file_ack` 1 and `file_saved`, in order. The file's bytes are equal.
  - `rx.shutdown()` in `finally`.
- [ ] **Step 3: Run, expect failures.** `python -m pytest tests/test_command_parser.py tests/test_ws_server.py -v`.
- [ ] **Step 4: Implement.**
  - Add four `_session_handlers` entries. `_dispatch_session` checks the receiver per packet family: `clipboard_*` needs `self._clipboard`, `file_*` needs `self._files`.
  - Add a shared `_file_id(p) -> str | None` validator.
  - `session_closed` calls each service's `drop` in its own `try`.
  - Add the seven frames to the docstring protocol blocks in `command_parser.py` and `ws_server.py`.
  - Thread `files` through `run_with_server`.
- [ ] **Step 5: Run the whole server suite, expect green.** `python -m pytest tests/ -v`.
- [ ] **Step 6: Commit.** `git add` the four files, then commit with the message `feat(server): file_start/chunk/end/cancel packets`.

### Task 3: Controller, headless and tray wiring

**Files:**
- Modify: `windows_server/gui/controller.py`, `windows_server/gui/application.py`, `windows_server/main.py`, `windows_server/tests/conftest.py`
- Test: `windows_server/tests/test_controller.py`, `windows_server/tests/test_gui_app.py`

**Interfaces:**
- Consumes: `FileReceiver`, `format_size` (Task 1); `FakeFileReceiver` (Task 2).
- Produces:
  - `ServerController(..., file_receiver_factory: Optional[Callable[..., Any]] = None)`, called as `factory(on_saved=callback)`.
  - The public signal `file_received = Signal(str, str, int)` (name, path, size), fed by a private `_file_saved` signal emitted from the worker.
  - `gui/application.py:reveal_in_explorer(path: str) -> None`: `subprocess.Popen(f'explorer /select,"{os.path.normpath(path)}"')`, monkeypatched in tests.

- [ ] **Step 1: Write the failing tests.**
  - `test_controller.py`:
    - The `ctrl` fixture passes a recording `file_receiver_factory`, as with `clips`.
    - `test_stop_shuts_the_file_receiver_down`
    - `test_file_saved_on_the_worker_reaches_the_gui_signal`: call `files[-1].on_saved("a.jpg", "C:/x/a.jpg", 10, "Pixel")` from a `threading.Thread` → `qtbot.waitSignal(ctrl.file_received)` args `["a.jpg", "C:/x/a.jpg", 10]`.
    - `test_file_packets_reach_the_controllers_receiver`
  - `test_gui_app.py`:
    - `test_file_received_shows_tray_message`: emit `("photo.jpg", path, 2_411_724)` → `("File received", "photo.jpg (2.3 MB)")` in `shell.messages`.
    - `test_clicking_the_file_message_reveals_it`: `tray.messageClicked.emit()` → `reveal_in_explorer` called with the path.
    - `test_clicking_another_message_reveals_nothing`: a file message, then `device_paired`, then a click → not called.
- [ ] **Step 2: Run, expect failures.** `python -m pytest tests/test_controller.py tests/test_gui_app.py -v`.
- [ ] **Step 3: Implement.**
  - The controller builds the receiver beside the clipboard and passes `files=` to `CommandParser`. `_teardown()` shuts it down in its own `try`.
  - `conftest.make_controller` passes `file_receiver_factory=FakeFileReceiver`.
  - `AppShell` routes every tray message through `_notify(title, text, icon=Information, reveal: str | None = None)`, which stores `_reveal_path`. It connects `tray.messageClicked`.
  - `main.py` builds a `FileReceiver()`, passes `files=` and shuts it down in its `finally`.
- [ ] **Step 4: Run the whole server suite, expect green.**
- [ ] **Step 5: Commit.** `feat(server): run a file receiver per start; tray notice opens the file`.

# Client

### Task 4: `FileSender`, the tab kind and the protocol block

**Files:**
- Modify: `flutter_app/pubspec.yaml` (`file_picker: ^13.4.1`; dev `fake_async`), `flutter_app/lib/models/tab_model.dart`, `flutter_app/lib/services/websocket_service.dart` (doc block only)
- Create: `flutter_app/lib/services/file_sender.dart`
- Test: `flutter_app/test/file_sender_test.dart`, `flutter_app/test/tab_model_test.dart`

**Interfaces:**
- Produces, in `file_sender.dart`:

```dart
const fileChunkSize = 32768;
const fileMaxSize = 2147483648;
enum TransferState { queued, sending, finishing, saved, failed, cancelled }
class OutgoingFile { const OutgoingFile({required this.name, required this.size, required this.open});
  final String name; final int size; final Stream<List<int>> Function() open; }
class FileTransfer {   // fields mutated only by FileSender
  String get id; String get name; int get size; int get ackedBytes; TransferState get state;
  String? get error; String? get savedName; bool get isFinished; double get progress; }
class FileSender extends ChangeNotifier {
  FileSender({required void Function(Map<String, dynamic>) send,
    required Stream<Map<String, dynamic>> messages, required Stream<bool> connection,
    required bool connected, Duration ackTimeout = const Duration(seconds: 15),
    int window = 4, int chunkSize = fileChunkSize, String Function()? newId});
  List<FileTransfer> get transfers;   // in enqueue order
  bool get idle;                      // nothing queued, sending or finishing
  void enqueue(List<OutgoingFile> files);
  void cancel(String id);             // queued → cancelled; active → file_cancel + cancelled
  void clearFinished();               // removes saved/failed/cancelled
}
String formatBytes(int n);            // same output as the server's format_size
```

- [ ] **Step 1: Write the failing tests.**
  - `tab_model_test`: `test('sendFile is a button-only kind')` and `test('sendFile tab restores after restart')`.
  - `file_sender_test`, all inside `fakeAsync`:
    - A `sent` list.
    - A broadcast `messages` controller and a broadcast `connection` controller.
    - Sources built from `StreamController<List<int>>` with `onPause`/`onResume` counters.
    - `newId` returns `'f1'`, `'f2'`, … .
  - **Chunking and the window:**
    - `'starts, chunks to 32 KB base64 and keeps at most 4 unacked'`: a 6 × 32768-byte source → `file_start` then exactly 4 `file_chunk` (seq 0–3, `base64Decode(data).length == 32768`), and the source is paused. Ack 0 → seq 4 is sent. Acking the rest → `file_end`, state `finishing`.
    - `'exact multiple sends no empty chunk'`: 65536 bytes → seq 0 and 1 only.
    - `'empty file sends start then end'`
  - **Results from the PC:**
    - `'saved uses the PC\'s final name'`: `file_saved {name:"a (1).jpg"}` → `saved`, and `savedName == 'a (1).jpg'`.
    - `'file_error maps to a message'`: `no_space` → `failed`, error `'Not enough space on the PC'`. Also `too_large` → `'Too big (max 2 GB)'`, `busy` → `'PC is busy, try again'`, `write_failed` → `'PC could not save the file'`, and anything else → `'Transfer failed, try again'`.
  - **Queue order and cancelling:**
    - `'files send one at a time'`: the second `file_start` appears only after the first is saved.
    - `'cancel of the active file sends file_cancel and starts the next'`
    - `'cancel of a queued file sends nothing'`
  - **Connection:**
    - `'disconnect fails the active file and the queue waits for reconnect'`: `connection.add(false)` → active `failed` `'Connection lost'` and the source subscription is cancelled. The next file starts only after `connection.add(true)`.
    - `'enqueue while disconnected waits'`
  - **Timeouts and bad sources:**
    - `'no ack for 15 s cancels with PC stopped responding'`: `elapse(14 s)` → still sending. `elapse(2 s)` → `file_cancel` sent and failed.
    - `'source longer than size fails locally'` → `'File changed while sending'` + `file_cancel`.
    - `'source shorter than size fails locally'`
    - `'source error fails with Could not read the file'`
  - **Limits, clearing, disposal:**
    - `'over 2 GB fails at enqueue without sending'`
    - `'clearFinished keeps active and queued'`
    - `'dispose cancels the active transfer'`
    - `'acks for another id are ignored'`
    - `formatBytes`: same five values as the server test.
- [ ] **Step 2: Run, expect failures.** `cd flutter_app && flutter pub get && flutter test test/file_sender_test.dart test/tab_model_test.dart`.
- [ ] **Step 3: Implement.**
  - **The tab kind.** Append `sendFile(label: 'Send file', icon: Icons.upload_file, movesCursor: false)` to `TabKind`.
  - **Chunking.** `FileSender` buffers source bytes in a `BytesBuilder` and emits full chunks, plus the final partial chunk when the source is done. It keeps a FIFO of in-flight chunk lengths to credit `ackedBytes` on each ack. It pauses the subscription when the in-flight count reaches `window` and resumes on an ack.
  - **Timeout.** One `Timer` is restarted on every chunk/end sent and every ack, and cancelled when nothing is owed.
  - **Packets.** Add the seven frames to the `websocket_service.dart` doc block.
- [ ] **Step 4: Run, expect pass**, then `flutter analyze` → no issues.
- [ ] **Step 5: Commit.** `feat(app): file sender with a 4-chunk ack window; send-file tab kind`. Include `pubspec.yaml` and `pubspec.lock`.

### Task 5: `SendFileBody`

**Files:**
- Create: `flutter_app/lib/widgets/send_file_body.dart`
- Test: `flutter_app/test/send_file_body_test.dart`

**Interfaces:**
- Consumes: `FileSender`, `FileTransfer`, `TransferState`, `formatBytes` (Task 4).
- Produces: `SendFileBody({Key? key, required FileSender sender, required bool connected, required Future<void> Function() onPick})`.
  - Keys: `'sendfile.pick'`, `'sendfile.clear'`, `'sendfile.item.<id>'`, `'sendfile.cancel.<id>'`.

- [ ] **Step 1: Write the failing tests.** Use a real `FileSender` with a recording `send` and in-memory sources.
  - **Picking:**
    - `'pick button calls onPick and is disabled while disconnected'`
    - `'empty state says where files land'`: the text contains `Downloads\\RemoteTouchpad`.
  - **One row per file.** `'rows show each state'` covers:
    - queued: `'Waiting'`
    - sending: `'<acked> of <size>'` via `formatBytes`, with a `LinearProgressIndicator`
    - finishing: `'Saving…'`
    - saved: `'Saved on PC as a (1).jpg'`
    - failed: its error text
    - cancelled: `'Cancelled'`
  - **Actions:**
    - `'× cancels; finished rows have no ×'`
    - `'Clear finished removes only finished rows'`
- [ ] **Step 2: Run, expect failures.** `flutter test test/send_file_body_test.dart`.
- [ ] **Step 3: Implement.**
  - A `ListenableBuilder` on the sender.
  - The big pick button: `FilledButton` styled like `ClipboardBody._bigButton`, 96 px tall in portrait, a 280 px left column in landscape.
  - The list uses `Card` + `ListTile` like the clipboard history.
  - Colours come from `AppTheme` only.
- [ ] **Step 4: Run, expect pass.** `flutter analyze` clean.
- [ ] **Step 5: Commit.** `feat(app): Send file tab body with progress, cancel and status`.

### Task 6: Host it in `HomeShell` with the picker

**Files:**
- Create: `flutter_app/lib/services/file_picking.dart`
- Modify: `flutter_app/lib/screens/home_shell.dart`
- Test: `flutter_app/test/home_shell_test.dart`

**Interfaces:**
- Consumes: Tasks 4–5.
- Produces:
  - `file_picking.dart`:
    - `Future<List<OutgoingFile>?> pickFilesToSend()`: `FilePicker.platform.pickFiles(allowMultiple: true, withReadStream: true)` → one `OutgoingFile` per `PlatformFile` with a non-null `readStream`. `open` returns that stream.
    - `Future<void> clearPickedFiles()` → `FilePicker.platform.clearTemporaryFiles()`, swallowing errors.
    - Adapt the call shape if the 13.x API differs: check `~/.pub-cache` after `pub get`.
  - `HomeShell` gains two optional parameters, `pickFiles` (default `pickFilesToSend`) and `clearPicked` (default `clearPickedFiles`).

- [ ] **Step 1: Write the failing tests** in `home_shell_test.dart`:
  - `'send file tab builds SendFileBody and hides sensitivity'`
  - `'picker result is queued even though the body was disposed'`:
    - Use an injected `pickFiles` that returns a `Completer`'s future.
    - Tap pick, then hide the app (lifecycle → hidden), then complete with one `OutgoingFile`, then resume.
    - The body shows that file's row. The shell is not connected, so the file stays `Waiting`.
  - `'switching tabs keeps the transfer list'`
  - `'clears picker temp files once the queue drains'`: `clearPicked` is called after the last transfer finishes or is cancelled, and not while one is queued.
- [ ] **Step 2: Run, expect failures.** `flutter test test/home_shell_test.dart`.
- [ ] **Step 3: Implement.**
  - The shell builds `_files = FileSender(send: wsService.sendJson, messages: wsService.messages, connection: wsService.connectionState, connected: wsService.isConnected)` in `initState`, and disposes it in `dispose`.
  - `_pickFiles()` awaits `widget.pickFiles()` and, if the shell is still mounted, enqueues the result. It touches no body state.
  - A listener on `_files` calls `clearPicked()` on the busy → idle edge, but only after a pick.
  - Add the `TabKind.sendFile` arm.
- [ ] **Step 4: Run the full client suite.** `flutter analyze && flutter test` → only `widget_test.dart` fails.
- [ ] **Step 5: Commit.** `feat(app): host the Send file tab in HomeShell`.

### Task 7: Docs and manual check

**Files:**
- Modify, uncommitted per Global Constraints: `CLAUDE.md` (protocol block: the seven frames; threading model: a FileReceiver worker as context 5; client structure: `FileSender` owned by `HomeShell`, picker in the shell) and `README.md` (one **Send file** feature bullet).

- [ ] **Step 1: Edit both files.** Leave them unstaged.
- [ ] **Step 2: Final verification.**
  - `cd windows_server && python -m pytest tests/ -v` → green.
  - `cd flutter_app && flutter analyze && flutter test` → only the known failure.
- [ ] **Step 3: Manual hardware check.** Run the spec's Manual list on a real phone and PC (`python main_gui.py`, `flutter run`). Record results in the hand-off message.
