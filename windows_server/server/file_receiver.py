# ─────────────────────────────────────────────────────────────────
# server/file_receiver.py  –  files sent from the phone's Send-file tab
# ─────────────────────────────────────────────────────────────────
"""
FileReceiver assembles files the phone streams over its WebSocket and saves
them to ``Downloads\\RemoteTouchpad``.

Protocol (after auth_ok)
------------------------
  C→S {"type":"file_start",  "id":<str>, "name":<str>, "size":<int>}
  C→S {"type":"file_chunk",  "id":<str>, "seq":<int>, "data":<base64>}
  C→S {"type":"file_end",    "id":<str>}
  C→S {"type":"file_cancel", "id":<str>}               // no reply
  S→C {"type":"file_ack",    "id":<str>, "seq":<int>}  // after the write
  S→C {"type":"file_saved",  "id":<str>, "name":<str>, "path":<str>}
  S→C {"type":"file_error",  "id":<str>, "reason":<str>}

``seq`` counts 0, 1, 2… with no gaps; a chunk carries at most CHUNK_SIZE raw
bytes. The phone keeps at most 4 chunks unacked, and a chunk is acked only
once it is on disk, so the window also throttles to disk speed. Reasons:
bad_request, too_large, no_space, busy, bad_sequence, size_mismatch,
write_failed. After an error the transfer is gone and later frames for its
id are dropped without a reply.

Threading
---------
Every public method only enqueues; base64 decoding and all file I/O run on
ONE daemon worker thread, so the asyncio loop never waits on the disk. The
transfer table is touched only on the worker and needs no lock.

Files
-----
Each transfer writes ``~<16 hex>.rtp.part`` in the save folder and is renamed
to its sanitised name at ``file_end`` (``name (1).ext`` on a collision; an
existing file is never overwritten). Partials are deleted on cancel, error,
``drop(session)`` (its socket closed) and ``shutdown()``; leftovers from a
crash are swept when a receiver is built. Logs carry names and sizes only.
"""

from __future__ import annotations

import base64
import binascii
import os
import queue
import re
import secrets
import shutil
import threading
from dataclasses import dataclass
from typing import Any, BinaryIO, Callable, Optional

from utils.logger import get_logger

MAX_FILE_SIZE = 2_147_483_648          # 2 GiB, inclusive
CHUNK_SIZE = 32_768                    # raw bytes per file_chunk
MAX_CHUNK_B64 = 43_692                 # base64 length of CHUNK_SIZE bytes
MAX_OPEN_PER_SESSION = 4
SPACE_MARGIN = 64 * 1024 * 1024
PART_SUFFIX = ".rtp.part"
MAX_NAME_UNITS = 180                   # UTF-16 units; room for folder + " (n)"
_MAX_EXT_CHARS = 16
_MAX_SUFFIX_TRIES = 1000

# Only our own partials: a received file may legitimately end in ".rtp.part".
_PART_RE = re.compile(r"~[0-9a-f]{16}" + re.escape(PART_SUFFIX))

_FORBIDDEN = set('<>:"/\\|?*')
_RESERVED = {"CON", "PRN", "AUX", "NUL",
             *(f"COM{i}" for i in range(1, 10)),
             *(f"LPT{i}" for i in range(1, 10))}

_log = get_logger("FileReceiver")


# ── Names and sizes ───────────────────────────────────────────────────────────

def _units(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


def sanitize_filename(name: str) -> str:
    """A safe file name for Windows: no folders, no forbidden or control
    characters, no reserved device name, at most MAX_NAME_UNITS long."""
    name = name.replace("\\", "/").rsplit("/", 1)[-1]
    name = "".join(c for c in name
                   if c not in _FORBIDDEN and ord(c) >= 0x20 and c != "\x7f")
    name = name.lstrip(" ").rstrip(" .")
    if not name:
        return "file"
    if name.split(".", 1)[0].rstrip(" ").upper() in _RESERVED:
        name = "_" + name
    if _units(name) > MAX_NAME_UNITS:
        stem, ext = name, ""
        dot = name.rfind(".")
        if dot > 0 and len(name) - dot - 1 <= _MAX_EXT_CHARS:
            stem, ext = name[:dot], name[dot:]
        # Cutting whole code points never splits a surrogate pair.
        while stem and _units(stem + ext) > MAX_NAME_UNITS:
            stem = stem[:-1]
        stem = stem.rstrip(" .")
        name = (stem or "file") + ext
    return name


def format_size(n: int) -> str:
    """``812 B``, ``4.0 KB``, ``2.3 MB``, ``1.2 GB`` (1024-based)."""
    if n < 1024:
        return f"{n} B"
    value = float(n)
    for unit in ("KB", "MB", "GB"):
        value /= 1024
        if value < 1024 or unit == "GB":
            return f"{value:.1f} {unit}"
    return f"{value:.1f} GB"   # unreachable


def default_dest_dir() -> str:
    """The user's Downloads known folder (honours a relocated Downloads),
    plus ``RemoteTouchpad``; ``~/Downloads/RemoteTouchpad`` as a fallback."""
    try:
        import ctypes
        import uuid
        from ctypes import wintypes

        class _GUID(ctypes.Structure):
            _fields_ = [("Data1", wintypes.DWORD), ("Data2", wintypes.WORD),
                        ("Data3", wintypes.WORD), ("Data4", ctypes.c_ubyte * 8)]

        guid = _GUID.from_buffer_copy(
            uuid.UUID("374DE290-123F-4565-9164-39C4925E467B").bytes_le)
        ptr = ctypes.c_void_p()
        shell32 = ctypes.windll.shell32
        ole32 = ctypes.windll.ole32
        ole32.CoTaskMemFree.argtypes = [ctypes.c_void_p]
        if shell32.SHGetKnownFolderPath(
                ctypes.byref(guid), 0, None, ctypes.byref(ptr)) != 0:
            raise OSError("SHGetKnownFolderPath failed")
        try:
            base = ctypes.wstring_at(ptr.value)
        finally:
            ole32.CoTaskMemFree(ptr)
    except Exception:
        base = os.path.join(os.path.expanduser("~"), "Downloads")
    return os.path.join(base, "RemoteTouchpad")


def _free_bytes(path: str) -> int:
    """Free space on the volume holding ``path`` (or its nearest existing
    ancestor). Tests monkeypatch this."""
    probe = os.path.abspath(path)
    while not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            break
        probe = parent
    return shutil.disk_usage(probe).free


# ── Service ───────────────────────────────────────────────────────────────────

_STOP = object()


class _Rejected(Exception):
    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


@dataclass
class _Transfer:
    name: str
    size: int
    part_path: str
    handle: Optional[BinaryIO]
    received: int = 0
    next_seq: int = 0


class FileReceiver:
    """See the module docstring. ``session`` is anything with ``send(dict)``
    and ``device_name``.

    ``on_saved(name, path, size, device_name)`` runs on the worker after a
    file is renamed into place. ``start_thread=False`` builds a receiver with
    no worker; tests then call ``run_pending()`` to drive it.
    """

    def __init__(self, dest_dir: Optional[str] = None,
                 on_saved: Optional[Callable[[str, str, int, Optional[str]], None]] = None,
                 start_thread: bool = True) -> None:
        self._dest = dest_dir or default_dest_dir()
        self._on_saved = on_saved
        self._jobs: "queue.Queue[Any]" = queue.Queue()
        self._transfers: dict[tuple[Any, str], _Transfer] = {}
        self._sweep()
        self._thread: Optional[threading.Thread] = None
        if start_thread:
            self._thread = threading.Thread(
                target=self._run, daemon=True, name="FileReceiver")
            self._thread.start()

    # ── Public API: safe from any thread, never blocks ────────────────────────

    def start(self, session: Any, file_id: str, name: str, size: int) -> None:
        self._enqueue(self._do_start, session, file_id, name, size)

    def chunk(self, session: Any, file_id: str, seq: int, data: str) -> None:
        self._enqueue(self._do_chunk, session, file_id, seq, data)

    def end(self, session: Any, file_id: str) -> None:
        self._enqueue(self._do_end, session, file_id)

    def cancel(self, session: Any, file_id: str) -> None:
        self._enqueue(self._do_cancel, session, file_id)

    def drop(self, session: Any) -> None:
        self._enqueue(self._do_drop, session)

    def shutdown(self) -> None:
        self._jobs.put(_STOP)
        if self._thread is not None:
            self._thread.join(timeout=2)
            if self._thread.is_alive():
                return   # stuck in a write; never race it for the table
        for key in list(self._transfers):
            self._discard(key)

    # ── Test hook ─────────────────────────────────────────────────────────────

    def run_pending(self) -> None:
        """Run every queued job on the calling thread."""
        while True:
            try:
                job = self._jobs.get_nowait()
            except queue.Empty:
                return
            if job is _STOP:
                return
            self._run_job(job)

    # ── Worker ────────────────────────────────────────────────────────────────

    def _enqueue(self, fn: Callable[..., None], *args: Any) -> None:
        self._jobs.put((fn, args))

    def _run(self) -> None:
        while True:
            job = self._jobs.get()
            if job is _STOP:
                return
            self._run_job(job)

    def _run_job(self, job: Any) -> None:
        fn, args = job
        try:
            fn(*args)
        except Exception as exc:
            _log.error("File %s failed: %s", fn.__name__, type(exc).__name__)

    def _sweep(self) -> None:
        try:
            names = os.listdir(self._dest)
        except OSError:
            return
        for n in names:
            if _PART_RE.fullmatch(n):
                try:
                    os.remove(os.path.join(self._dest, n))
                except OSError as exc:
                    _log.warning("Could not remove leftover %s: %s", n, exc)

    # ── Steps (worker thread only) ────────────────────────────────────────────

    def _do_start(self, session: Any, file_id: str, name: str, size: int) -> None:
        key = (session, file_id)
        if key in self._transfers:
            self._fail(key, "bad_request")
            return
        try:
            if size > MAX_FILE_SIZE:
                raise _Rejected("too_large")
            open_here = sum(1 for (s, _) in self._transfers if s is session)
            if open_here >= MAX_OPEN_PER_SESSION:
                raise _Rejected("busy")
            if _free_bytes(self._dest) < size + SPACE_MARGIN:
                raise _Rejected("no_space")
            try:
                os.makedirs(self._dest, exist_ok=True)
                part = os.path.join(
                    self._dest, "~" + secrets.token_hex(8) + PART_SUFFIX)
                handle = open(part, "xb")
            except OSError as exc:
                _log.error("Could not create a file in %s: %s", self._dest, exc)
                raise _Rejected("write_failed") from exc
        except _Rejected as rej:
            self._reply_error(session, file_id, rej.reason)
            return
        self._transfers[key] = _Transfer(
            name=sanitize_filename(name), size=size, part_path=part,
            handle=handle)

    def _do_chunk(self, session: Any, file_id: str, seq: int, data: str) -> None:
        key = (session, file_id)
        t = self._transfers.get(key)
        if t is None:
            _log.debug("Chunk for unknown file id dropped")
            return
        try:
            raw = base64.b64decode(data, validate=True)
        except (binascii.Error, ValueError):
            self._fail(key, "bad_request")
            return
        if len(raw) > CHUNK_SIZE:
            self._fail(key, "bad_request")
            return
        if seq != t.next_seq:
            self._fail(key, "bad_sequence")
            return
        if t.received + len(raw) > t.size:
            self._fail(key, "size_mismatch")
            return
        try:
            self._write(t, raw)
        except OSError as exc:
            _log.error("Write to %s failed: %s", t.name, exc)
            self._fail(key, "write_failed")
            return
        t.received += len(raw)
        t.next_seq += 1
        session.send({"type": "file_ack", "id": file_id, "seq": seq})

    def _write(self, transfer: _Transfer, data: bytes) -> None:
        assert transfer.handle is not None
        transfer.handle.write(data)

    def _do_end(self, session: Any, file_id: str) -> None:
        key = (session, file_id)
        t = self._transfers.get(key)
        if t is None:
            return
        if t.received != t.size:
            self._fail(key, "size_mismatch")
            return
        try:
            assert t.handle is not None
            t.handle.close()
            t.handle = None
            final = self._rename_into_place(t)
        except OSError as exc:
            _log.error("Saving %s failed: %s", t.name, exc)
            self._fail(key, "write_failed")
            return
        del self._transfers[key]
        saved_name = os.path.basename(final)
        session.send({"type": "file_saved", "id": file_id,
                      "name": saved_name, "path": final})
        device = getattr(session, "device_name", None)
        _log.info("Received %s (%s) from %s",
                  saved_name, format_size(t.size), device or "phone")
        if self._on_saved is not None:
            try:
                self._on_saved(saved_name, final, t.size, device)
            except Exception as exc:
                _log.error("on_saved callback failed: %s", exc)

    def _rename_into_place(self, t: _Transfer) -> str:
        stem, ext = os.path.splitext(t.name)
        for n in range(_MAX_SUFFIX_TRIES):
            candidate = t.name if n == 0 else f"{stem} ({n}){ext}"
            target = os.path.join(self._dest, candidate)
            try:
                os.rename(t.part_path, target)
                return target
            except FileExistsError:
                continue
        raise OSError("no free name for " + t.name)

    def _do_cancel(self, session: Any, file_id: str) -> None:
        self._discard((session, file_id))

    def _do_drop(self, session: Any) -> None:
        for key in [k for k in self._transfers if k[0] is session]:
            self._discard(key)

    # ── Helpers ───────────────────────────────────────────────────────────────

    def _discard(self, key: tuple[Any, str]) -> None:
        t = self._transfers.pop(key, None)
        if t is None:
            return
        if t.handle is not None:
            try:
                t.handle.close()
            except OSError:
                pass
        try:
            os.remove(t.part_path)
        except FileNotFoundError:
            pass
        except OSError as exc:
            _log.warning("Could not remove partial %s: %s", t.part_path, exc)

    def _fail(self, key: tuple[Any, str], reason: str) -> None:
        self._discard(key)
        self._reply_error(key[0], key[1], reason)

    @staticmethod
    def _reply_error(session: Any, file_id: str, reason: str) -> None:
        _log.warning("File transfer rejected: %s", reason)
        session.send({"type": "file_error", "id": file_id, "reason": reason})
