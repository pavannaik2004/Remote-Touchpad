"""Foreground-app classification used by the Presentation tab's Start key."""
import pytest

from server.foreground import classify, foreground_app


@pytest.mark.parametrize("proc,title,expected", [
    ("POWERPNT.EXE", "Deck - PowerPoint", "powerpoint"),
    ("powerpnt.exe", "PowerPoint Slide Show - Deck", "powerpoint"),
    (r"C:\Program Files\Microsoft Office\root\Office16\POWERPNT.EXE", "Deck", "powerpoint"),
    ("chrome.exe", "Q3 review - Google Slides - Google Chrome", "slides"),
    ("msedge.exe", "Q3 review - Google Slides - Work - Microsoft Edge", "slides"),
    ("chrome.exe", "Inbox - Gmail", "other"),
    ("notepad.exe", "Google Slides notes.txt - Notepad", "other"),   # only browsers count
    ("", "", "other"),
])
def test_classify(proc, title, expected):
    assert classify(proc, title) == expected


def test_foreground_app_never_raises():
    assert foreground_app() in ("powerpoint", "slides", "other")
