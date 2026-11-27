"""FileReceiver: sanitised names, chunk assembly, errors and cleanup.

Driven one step at a time: ``start_thread=False`` + ``run_pending()``, with
files written under pytest's ``tmp_path``.
"""
import base64
import os

import pytest

import server.file_receiver as fr
from server.file_receiver import (
    CHUNK_SIZE, MAX_FILE_SIZE, MAX_OPEN_PER_SESSION, PART_SUFFIX, SPACE_MARGIN,
    FileReceiver, format_size, sanitize_filename,
)


class RecordingSession:
    def __init__(self, name="Pixel"):
        self.sent = []
        self.device_name = name

    def send(self, msg):
        self.sent.append(msg)


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


@pytest.fixture
def saved():
    return []


@pytest.fixture
def rx(tmp_path, saved):
    r = FileReceiver(dest_dir=str(tmp_path), start_thread=False,
                     on_saved=lambda *a: saved.append(a))
    yield r
    r.shutdown()


@pytest.fixture
def s():
    return RecordingSession()


def parts(tmp_path):
    return list(tmp_path.glob("*" + PART_SUFFIX))


def error(file_id, reason):
    return {"type": "file_error", "id": file_id, "reason": reason}


def send_file(rx, s, file_id, name, data):
    rx.start(s, file_id, name, len(data))
    for i, off in enumerate(range(0, len(data), CHUNK_SIZE)):
        rx.chunk(s, file_id, i, b64(data[off:off + CHUNK_SIZE]))
    rx.end(s, file_id)
    rx.run_pending()


# ── sanitize_filename ─────────────────────────────────────────────────────────

@pytest.mark.parametrize("raw, clean", [
    ("photo.jpg", "photo.jpg"),
    ("../../x.txt", "x.txt"),
    ("..\\..\\x", "x"),
    ("primary:DCIM/IMG.jpg", "IMG.jpg"),
    ("msf:1234", "msf1234"),
    ("CON.txt", "_CON.txt"),
    ("nul", "_nul"),
    ("com1.tar.gz", "_com1.tar.gz"),
    ("a<b>|?*.txt", "ab.txt"),
    ("name. . ", "name"),
    ("", "file"),
    ("..", "file"),
    ("  lead.txt", "lead.txt"),
    ("café 😀.png", "café 😀.png"),
    ("tab\there.txt", "tabhere.txt"),
    ('q"uote.txt', "quote.txt"),
])
def test_sanitize(raw, clean):
    assert sanitize_filename(raw) == clean


def test_sanitize_caps_length_and_keeps_extension():
    out = sanitize_filename("a" * 400 + ".jpeg")
    assert out.endswith(".jpeg")
    assert len(out.encode("utf-16-le")) // 2 <= 180


def test_sanitize_counts_emoji_as_two_units():
    out = sanitize_filename("😀" * 200 + ".png")
    assert out.endswith(".png")
    assert len(out.encode("utf-16-le")) // 2 <= 180
    out.encode("utf-8")   # never cut through a surrogate pair


# ── format_size ───────────────────────────────────────────────────────────────

@pytest.mark.parametrize("n, text", [
    (0, "0 B"), (812, "812 B"), (4096, "4.0 KB"),
    (2_411_724, "2.3 MB"), (1_288_490_189, "1.2 GB"),
])
def test_format_size(n, text):
    assert format_size(n) == text


# ── assembly ──────────────────────────────────────────────────────────────────

def test_chunks_assemble_into_the_saved_file(rx, s, tmp_path):
    data = os.urandom(70_000)
    send_file(rx, s, "f1", "v.bin", data)
    assert (tmp_path / "v.bin").read_bytes() == data
    assert s.sent == [{"type": "file_ack", "id": "f1", "seq": i} for i in range(3)] + [
        {"type": "file_saved", "id": "f1", "name": "v.bin",
         "path": str(tmp_path / "v.bin")}]
    assert not parts(tmp_path)


def test_empty_file_saves(rx, s, tmp_path):
    rx.start(s, "f1", "empty.txt", 0)
    rx.end(s, "f1")
    rx.run_pending()
    assert (tmp_path / "empty.txt").read_bytes() == b""
    assert s.sent[-1]["type"] == "file_saved"


def test_collision_gets_a_suffix(rx, s, tmp_path):
    (tmp_path / "a.txt").write_bytes(b"original")
    send_file(rx, s, "f1", "a.txt", b"one")
    assert s.sent[-1]["name"] == "a (1).txt"
    send_file(rx, s, "f2", "a.txt", b"two")
    assert s.sent[-1]["name"] == "a (2).txt"
    assert (tmp_path / "a.txt").read_bytes() == b"original"
    assert (tmp_path / "a (1).txt").read_bytes() == b"one"
    assert (tmp_path / "a (2).txt").read_bytes() == b"two"


def test_saved_name_is_sanitised(rx, s, tmp_path):
    send_file(rx, s, "f1", "../../evil.txt", b"x")
    assert s.sent[-1]["name"] == "evil.txt"
    assert (tmp_path / "evil.txt").exists()


def test_on_saved_called(rx, s, tmp_path, saved):
    send_file(rx, s, "f1", "v.bin", b"12345")
    assert saved == [("v.bin", str(tmp_path / "v.bin"), 5, "Pixel")]


def test_dest_dir_is_created_on_first_file(tmp_path):
    dest = tmp_path / "sub" / "RemoteTouchpad"
    r = FileReceiver(dest_dir=str(dest), start_thread=False)
    s = RecordingSession()
    send_file(r, s, "f1", "a.txt", b"hi")
    assert (dest / "a.txt").read_bytes() == b"hi"


# ── rejections ────────────────────────────────────────────────────────────────

def test_too_large(rx, s, tmp_path, monkeypatch):
    monkeypatch.setattr(fr, "_free_bytes", lambda path: 10 * MAX_FILE_SIZE)
    rx.start(s, "f1", "big.bin", MAX_FILE_SIZE + 1)
    rx.run_pending()
    assert s.sent == [error("f1", "too_large")]
    assert not parts(tmp_path)


def test_max_size_is_allowed(rx, s, tmp_path, monkeypatch):
    monkeypatch.setattr(fr, "_free_bytes", lambda path: 10 * MAX_FILE_SIZE)
    rx.start(s, "f1", "big.bin", MAX_FILE_SIZE)
    rx.run_pending()
    assert s.sent == []
    assert len(parts(tmp_path)) == 1


def test_no_space(rx, s, tmp_path, monkeypatch):
    monkeypatch.setattr(fr, "_free_bytes", lambda path: 1000 + SPACE_MARGIN - 1)
    rx.start(s, "f1", "a.bin", 1000)
    rx.run_pending()
    assert s.sent == [error("f1", "no_space")]
    assert not parts(tmp_path)


def test_busy(rx, s, tmp_path):
    for i in range(MAX_OPEN_PER_SESSION):
        rx.start(s, f"f{i}", "a.bin", 10)
    rx.start(s, "extra", "a.bin", 10)
    other = RecordingSession()
    rx.start(other, "f0", "a.bin", 10)
    rx.run_pending()
    assert s.sent == [error("extra", "busy")]
    assert other.sent == []


def test_duplicate_id_aborts_the_old_transfer(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 10)
    rx.run_pending()
    assert len(parts(tmp_path)) == 1
    rx.start(s, "f1", "b.bin", 10)
    rx.run_pending()
    assert s.sent == [error("f1", "bad_request")]
    assert not parts(tmp_path)


def test_bad_sequence(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 100)
    rx.chunk(s, "f1", 0, b64(b"x" * 10))
    rx.chunk(s, "f1", 2, b64(b"x" * 10))
    rx.run_pending()
    assert s.sent == [{"type": "file_ack", "id": "f1", "seq": 0},
                      error("f1", "bad_sequence")]
    assert not parts(tmp_path)


def test_too_many_bytes(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 10)
    rx.chunk(s, "f1", 0, b64(b"x" * 20))
    rx.run_pending()
    assert s.sent == [error("f1", "size_mismatch")]
    assert not parts(tmp_path)


def test_too_few_bytes_at_end(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 10)
    rx.chunk(s, "f1", 0, b64(b"x" * 5))
    rx.end(s, "f1")
    rx.run_pending()
    assert s.sent[-1] == error("f1", "size_mismatch")
    assert not parts(tmp_path)
    assert not (tmp_path / "a.bin").exists()


def test_bad_base64(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 10)
    rx.chunk(s, "f1", 0, "@@@")
    rx.run_pending()
    assert s.sent == [error("f1", "bad_request")]
    assert not parts(tmp_path)


def test_oversized_chunk_is_rejected(rx, s, tmp_path, monkeypatch):
    monkeypatch.setattr(fr, "_free_bytes", lambda path: 10 * MAX_FILE_SIZE)
    rx.start(s, "f1", "a.bin", CHUNK_SIZE * 2)
    rx.chunk(s, "f1", 0, b64(b"x" * (CHUNK_SIZE + 1)))
    rx.run_pending()
    assert s.sent == [error("f1", "bad_request")]


def test_frames_after_an_error_get_no_reply(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 100)
    rx.chunk(s, "f1", 1, b64(b"x"))
    rx.chunk(s, "f1", 2, b64(b"x"))
    rx.chunk(s, "f1", 3, b64(b"x"))
    rx.end(s, "f1")
    rx.cancel(s, "f1")
    rx.run_pending()
    assert s.sent == [error("f1", "bad_sequence")]


# ── cleanup ───────────────────────────────────────────────────────────────────

def test_cancel_deletes_the_part(rx, s, tmp_path):
    rx.start(s, "f1", "a.bin", 100)
    rx.chunk(s, "f1", 0, b64(b"x" * 10))
    rx.run_pending()
    assert len(parts(tmp_path)) == 1
    rx.cancel(s, "f1")
    rx.run_pending()
    assert not parts(tmp_path)
    assert s.sent == [{"type": "file_ack", "id": "f1", "seq": 0}]


def test_drop_only_touches_that_session(rx, tmp_path):
    a, b = RecordingSession(), RecordingSession()
    rx.start(a, "f1", "a.bin", 2)
    rx.start(b, "f1", "b.bin", 2)
    rx.run_pending()
    assert len(parts(tmp_path)) == 2
    rx.drop(a)
    rx.run_pending()
    assert len(parts(tmp_path)) == 1
    rx.chunk(b, "f1", 0, b64(b"ok"))
    rx.end(b, "f1")
    rx.run_pending()
    assert (tmp_path / "b.bin").read_bytes() == b"ok"
    assert not (tmp_path / "a.bin").exists()
    assert a.sent == []


def test_shutdown_deletes_open_parts(tmp_path):
    r = FileReceiver(dest_dir=str(tmp_path), start_thread=False)
    s = RecordingSession()
    r.start(s, "f1", "a.bin", 100)
    r.run_pending()
    assert len(parts(tmp_path)) == 1
    r.shutdown()
    assert not parts(tmp_path)


def test_leftover_parts_are_swept_on_start(tmp_path):
    (tmp_path / ("~0123456789abcdef" + PART_SUFFIX)).write_bytes(b"junk")
    (tmp_path / "keep.txt").write_bytes(b"keep")
    FileReceiver(dest_dir=str(tmp_path), start_thread=False)
    assert sorted(p.name for p in tmp_path.iterdir()) == ["keep.txt"]


def test_write_failure_reports_and_worker_survives(rx, s, tmp_path, monkeypatch):
    real = FileReceiver._write
    calls = {"n": 0}

    def flaky(self, transfer, data):
        calls["n"] += 1
        if calls["n"] == 1:
            raise OSError("disk gone")
        return real(self, transfer, data)

    monkeypatch.setattr(FileReceiver, "_write", flaky)
    rx.start(s, "f1", "a.bin", 2)
    rx.chunk(s, "f1", 0, b64(b"ok"))
    rx.run_pending()
    assert s.sent == [error("f1", "write_failed")]
    assert not parts(tmp_path)
    send_file(rx, s, "f2", "b.bin", b"ok")
    assert (tmp_path / "b.bin").read_bytes() == b"ok"


def test_worker_thread_processes_jobs(tmp_path):
    import time
    r = FileReceiver(dest_dir=str(tmp_path))
    s = RecordingSession()
    try:
        r.start(s, "f1", "a.txt", 2)
        r.chunk(s, "f1", 0, b64(b"hi"))
        r.end(s, "f1")
        for _ in range(200):
            if s.sent and s.sent[-1]["type"] == "file_saved":
                break
            time.sleep(0.01)
        assert (tmp_path / "a.txt").read_bytes() == b"hi"
    finally:
        r.shutdown()


def test_sweep_spares_a_received_file_that_ends_in_rtp_part(tmp_path):
    s = RecordingSession()
    r = FileReceiver(dest_dir=str(tmp_path), start_thread=False)
    send_file(r, s, "f1", "notes.rtp.part", b"mine")
    assert (tmp_path / "notes.rtp.part").read_bytes() == b"mine"
    FileReceiver(dest_dir=str(tmp_path), start_thread=False)   # next start
    assert (tmp_path / "notes.rtp.part").read_bytes() == b"mine"
