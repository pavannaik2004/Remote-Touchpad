"""Unit tests for CommandParser.

The parser is pure dispatch, so tests drive it against a recording double
rather than a real ActionExecutor.
"""
import pytest

from server.command_parser import CommandParser


class FakeExecutor:
    """Records every call as (name, args)."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name, args))
        return record


@pytest.fixture
def parser():
    p = CommandParser(FakeExecutor())
    return p


def test_scroll_passes_both_axes(parser):
    parser.parse_and_execute({"type": "scroll", "dx": 3.5, "dy": -7.0})
    assert parser._executor.calls == [("scroll", (3.5, -7.0))]


def test_scroll_fling_passes_both_axes(parser):
    parser.parse_and_execute({"type": "scroll_fling", "vx": 1.0, "vy": 2.0})
    assert parser._executor.calls == [("scroll_fling", (1.0, 2.0))]


def test_zoom_phases_dispatch_to_distinct_methods(parser):
    parser.parse_and_execute({"type": "zoom", "phase": "start", "scale": 1.0})
    parser.parse_and_execute({"type": "zoom", "phase": "update", "scale": 1.1})
    parser.parse_and_execute({"type": "zoom", "phase": "end", "scale": 1.0})
    assert parser._executor.calls == [
        ("zoom_start", ()),
        ("zoom_update", (1.1,)),
        ("zoom_end", ()),
    ]


@pytest.mark.parametrize(
    "name", ["app_prev", "app_next", "task_view", "desktop_prev", "desktop_next"]
)
def test_new_actions_dispatch(parser, name):
    parser.parse_and_execute({"type": "action", "name": name})
    assert parser._executor.calls == [(name, ())]


def test_on_client_disconnected_releases_everything(parser):
    parser.on_client_disconnected()
    assert parser._executor.calls == [("release_all", ())]


def test_malformed_packets_never_raise(parser):
    parser.parse_and_execute({"type": "scroll"})                  # missing dx/dy
    parser.parse_and_execute({"type": "zoom", "phase": "wat"})    # bad phase
    parser.parse_and_execute({"type": "nope"})                    # unknown type
    parser.parse_and_execute({})                                  # no type
    assert parser._executor.calls == []
