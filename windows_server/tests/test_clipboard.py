"""Tests for server/clipboard.py.

The three OS functions are monkeypatched onto a fake clipboard, and the
service is built without its worker thread (start_thread=False) so each test
drives queued jobs and polls one step at a time.
"""
import json
import logging
import time

import pytest

from server import clipboard
from server.clipboard import (
    CLIPBOARD_MAX_FRAME, ClipboardBusy, ClipboardService, fit_text,
    from_windows, to_windows,
)


class FakeOS:
    def __init__(self):
        self.text = None
        self.seq = 1
        self.writes = []
        self.busy = False

    def read(self):
        if self.busy:
            raise ClipboardBusy()
        return self.text

    def write(self, text):
        if self.busy:
            raise ClipboardBusy()
        self.writes.append(text)
        self.text = text
        self.seq += 1

    def sequence(self):
        return self.seq


class RecordingSession:
    def __init__(self):
        self.sent = []

    def send(self, msg):
        self.sent.append(msg)


@pytest.fixture
def fake_os(monkeypatch):
    fake = FakeOS()
    monkeypatch.setattr(clipboard, "_read_text", fake.read)
    monkeypatch.setattr(clipboard, "_write_text", fake.write)
    monkeypatch.setattr(clipboard, "_sequence", fake.sequence)
    return fake


@pytest.fixture
def svc(fake_os):
    return ClipboardService(start_thread=False)


def frame(text, truncated=False):
    return {"type": "clipboard", "text": text, "truncated": truncated}


# ── get / set ────────────────────────────────────────────────────────────────

def test_get_replies_with_the_pc_text(svc, fake_os):
    fake_os.text = "a\r\nb"
    s = RecordingSession()
    svc.get(s)
    svc.run_pending()
    assert s.sent == [frame("a\nb")]


def test_get_with_no_text_replies_empty(svc, fake_os):
    s = RecordingSession()
    svc.get(s)
    svc.run_pending()
    assert s.sent == [frame("")]


def test_get_truncates_a_huge_clipboard(svc, fake_os):
    fake_os.text = "x" * 1_000_000
    s = RecordingSession()
    svc.get(s)
    svc.run_pending()
    (msg,) = s.sent
    assert msg["truncated"] is True
    assert len(json.dumps(msg).encode()) <= CLIPBOARD_MAX_FRAME


def test_set_writes_windows_line_ends(svc, fake_os):
    svc.set("a\nb")
    svc.run_pending()
    assert fake_os.writes == ["a\r\nb"]


def test_nothing_runs_until_the_worker_takes_the_job(svc, fake_os):
    svc.set("x")
    assert fake_os.writes == []


# ── watch ────────────────────────────────────────────────────────────────────

def test_first_watcher_is_not_sent_the_existing_clipboard(svc, fake_os):
    fake_os.text, fake_os.seq = "old", 7
    s = RecordingSession()
    svc.watch(s, True)
    svc.run_pending()
    svc.poll()
    assert s.sent == []


def test_change_reaches_every_watcher_once(svc, fake_os):
    a, b = RecordingSession(), RecordingSession()
    svc.watch(a, True)
    svc.watch(b, True)
    svc.run_pending()
    fake_os.text, fake_os.seq = "new", fake_os.seq + 1
    svc.poll()
    svc.poll()
    assert a.sent == b.sent == [frame("new")]


def test_pushed_text_has_unix_line_ends(svc, fake_os):
    s = RecordingSession()
    svc.watch(s, True)
    svc.run_pending()
    fake_os.text, fake_os.seq = "1\r\n2", fake_os.seq + 1
    svc.poll()
    assert s.sent == [frame("1\n2")]


def test_set_is_not_echoed_to_watchers(svc, fake_os):
    s = RecordingSession()
    svc.watch(s, True)
    svc.set("from phone")
    svc.run_pending()
    svc.poll()
    assert s.sent == []


def test_non_text_change_is_not_pushed(svc, fake_os):
    s = RecordingSession()
    svc.watch(s, True)
    svc.run_pending()
    fake_os.text, fake_os.seq = None, fake_os.seq + 1
    svc.poll()
    assert s.sent == []


def test_watch_off_and_drop_stop_pushes(svc, fake_os):
    a, b, c = RecordingSession(), RecordingSession(), RecordingSession()
    for s in (a, b, c):
        svc.watch(s, True)
    svc.watch(a, False)
    svc.drop(b)
    svc.run_pending()
    fake_os.text, fake_os.seq = "new", fake_os.seq + 1
    svc.poll()
    assert a.sent == b.sent == []
    assert c.sent == [frame("new")]


def test_poll_does_nothing_without_watchers(svc, fake_os, monkeypatch):
    calls = []
    monkeypatch.setattr(clipboard, "_sequence", lambda: calls.append(1) or 1)
    svc.poll()
    assert calls == []


def test_busy_clipboard_replies_empty_and_worker_survives(svc, fake_os):
    s = RecordingSession()
    svc.watch(s, True)
    svc.run_pending()
    fake_os.busy = True
    svc.get(s)
    svc.run_pending()
    assert s.sent == [frame("")]
    fake_os.text, fake_os.seq = "later", fake_os.seq + 1
    svc.poll()                       # busy: nothing, but the change is not lost
    fake_os.busy = False
    svc.poll()
    assert s.sent == [frame(""), frame("later")]


def test_failing_job_does_not_stop_later_jobs(svc, fake_os):
    fake_os.busy = True
    svc.set("lost")
    fake_os_s = RecordingSession()
    svc.get(fake_os_s)
    svc.run_pending()
    assert fake_os_s.sent == [frame("")]


def test_poll_failure_is_logged_once(svc, fake_os, caplog):
    s = RecordingSession()
    svc.watch(s, True)
    svc.run_pending()
    fake_os.busy = True
    fake_os.seq += 1
    with caplog.at_level(logging.WARNING):
        for _ in range(3):
            svc.poll()
    assert len([r for r in caplog.records if r.levelno >= logging.WARNING]) == 1


def test_logs_never_contain_clipboard_text(svc, fake_os, caplog):
    s = RecordingSession()
    with caplog.at_level(logging.DEBUG):
        svc.watch(s, True)
        svc.set("s3cret")
        svc.get(s)
        svc.run_pending()
        fake_os.text, fake_os.seq = "pa55word" * 20_000, fake_os.seq + 1
        svc.poll()
    assert "s3cret" not in caplog.text
    assert "pa55word" not in caplog.text


# ── text helpers ─────────────────────────────────────────────────────────────

def test_to_windows_converts_lone_newlines_only():
    assert to_windows("a\nb\r\nc") == "a\r\nb\r\nc"


def test_from_windows_converts_crlf():
    assert from_windows("a\r\nb\nc") == "a\nb\nc"


def test_fit_text_keeps_short_text():
    assert fit_text("hi") == ("hi", False)


@pytest.mark.parametrize("ch", ["x", "é", "😀"])
def test_fit_text_caps_the_encoded_frame(ch):
    text, cut = fit_text(ch * 70_000)

    def size(t):
        return len(json.dumps(
            {"type": "clipboard", "text": t, "truncated": True}).encode())

    assert cut
    assert set(text) == {ch}
    assert size(text) <= CLIPBOARD_MAX_FRAME
    assert size(text + ch) > CLIPBOARD_MAX_FRAME


# ── real worker thread ───────────────────────────────────────────────────────

def test_threaded_service_answers_get_and_shuts_down(fake_os):
    fake_os.text = "hello"
    service = ClipboardService()
    s = RecordingSession()
    try:
        service.get(s)
        deadline = time.monotonic() + 2
        while not s.sent and time.monotonic() < deadline:
            time.sleep(0.01)
        assert s.sent == [frame("hello")]
    finally:
        service.shutdown()
    assert not service._thread.is_alive()


def test_threaded_service_pushes_changes_while_watching(fake_os, monkeypatch):
    monkeypatch.setattr(clipboard, "POLL_INTERVAL", 0.02)
    service = ClipboardService()
    s = RecordingSession()
    try:
        service.watch(s, True)
        time.sleep(0.1)
        fake_os.text, fake_os.seq = "copied", fake_os.seq + 1
        deadline = time.monotonic() + 2
        while not s.sent and time.monotonic() < deadline:
            time.sleep(0.01)
        assert s.sent == [frame("copied")]
    finally:
        service.shutdown()
