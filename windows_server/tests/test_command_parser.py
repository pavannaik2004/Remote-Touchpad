"""Unit tests for CommandParser.

The parser is pure dispatch, so tests drive it against a recording double
rather than a real ActionExecutor.
"""
import pytest

from server.action_executor import ActionExecutor
from server.command_parser import CommandParser
from tests.fakes import FakeExecutor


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


def test_parser_only_calls_methods_the_real_executor_has():
    """Pin the one silent-failure mode in the protocol.

    _handle_* methods resolve executor attributes lazily, and
    parse_and_execute() swallows all exceptions — so a typo in a handler's
    executor call (e.g. ex.zoom_strat instead of ex.zoom_start) would be a
    silently dead gesture that no other test catches, because FakeExecutor's
    __getattr__ answers to any name. This test pins today's verified-clean
    state by cross-checking every name the parser actually called, and every
    name in its eager _actions dict, against the real ActionExecutor class.
    """
    p = CommandParser(FakeExecutor())
    for pkt in [
        {"type": "move", "dx": 1.0, "dy": 1.0},
        {"type": "click", "button": "left"},
        {"type": "scroll", "dx": 1.0, "dy": 1.0},
        {"type": "scroll_fling", "vx": 1.0, "vy": 1.0},
        {"type": "zoom", "phase": "start", "scale": 1.0},
        {"type": "zoom", "phase": "update", "scale": 1.1},
        {"type": "zoom", "phase": "end", "scale": 1.0},
        {"type": "key", "text": "a"},
        {"type": "drag", "state": "start"},
        {"type": "drag", "state": "end"},
        {"type": "present", "action": "next"},
        {"type": "laser", "on": True},
    ]:
        p.parse_and_execute(pkt)
    p.on_client_disconnected()
    for name, _ in p._executor.calls:
        assert hasattr(ActionExecutor, name), name
    for name in p._actions:
        assert hasattr(ActionExecutor, name), name


# ── Presentation ─────────────────────────────────────────────────────────────

def test_present_dispatches_each_action(parser):
    for a in ("next", "prev", "start", "end", "black"):
        parser.parse_and_execute({"type": "present", "action": a})
    parser.parse_and_execute({"type": "present", "action": "NEXT"})
    assert parser._executor.calls == [
        ("present", ("next",)), ("present", ("prev",)), ("present", ("start",)),
        ("present", ("end",)), ("present", ("black",)), ("present", ("next",)),
    ]


def test_present_unknown_action_dropped(parser):
    parser.parse_and_execute({"type": "present", "action": "rewind"})
    parser.parse_and_execute({"type": "present"})
    assert parser._executor.calls == []


def test_laser_on_off_dispatch(parser):
    parser.parse_and_execute({"type": "laser", "on": True})
    parser.parse_and_execute({"type": "laser", "on": False})
    assert parser._executor.calls == [("set_laser", (True,)), ("set_laser", (False,))]


@pytest.mark.parametrize("packet", [
    {"type": "laser", "on": "true"},
    {"type": "laser", "on": 1},
    {"type": "laser", "on": None},
    {"type": "laser"},
])
def test_laser_non_bool_dropped(parser, packet):
    parser.parse_and_execute(packet)
    assert parser._executor.calls == []


def test_disconnect_releases_laser_by_default(parser):
    parser.on_client_disconnected()
    assert parser._executor.calls == [("release_all", ())]


def test_disconnect_can_keep_device_state(parser):
    parser.on_client_disconnected(keep_device_state=True)
    assert parser._executor.calls == [
        ("release_all", (), {"keep_device_state": True})]


# ── hotkey + media actions ───────────────────────────────────────────────────

def test_hotkey_dispatches(parser):
    parser.parse_and_execute({"type": "hotkey", "keys": ["ctrl", "shift", "t"]})
    assert parser._executor.calls == [("hotkey", (["ctrl", "shift", "t"],))]


@pytest.mark.parametrize("packet", [
    {"type": "hotkey", "keys": []},
    {"type": "hotkey", "keys": ["ctrl", "shift", "alt", "win", "t"]},
    {"type": "hotkey", "keys": ["ctrl", "ctrl"]},
    {"type": "hotkey", "keys": ["Ctrl", "c"]},
    {"type": "hotkey", "keys": ["escape"]},
    {"type": "hotkey", "keys": ["sleep"]},
    {"type": "hotkey", "keys": "ctrl+c"},
    {"type": "hotkey", "keys": [1]},
    {"type": "hotkey"},
])
def test_bad_hotkey_dropped(parser, packet):
    parser.parse_and_execute(packet)
    assert parser._executor.calls == []


@pytest.mark.parametrize(
    "name", ["media_play_pause", "media_next", "media_prev", "media_stop"]
)
def test_media_actions_dispatch(parser, name):
    parser.parse_and_execute({"type": "action", "name": name})
    assert parser._executor.calls == [(name, ())]


# ── key_down / key_up (held keys) ────────────────────────────────────────────

@pytest.mark.parametrize("ptype", ["key_down", "key_up"])
def test_held_key_packets_dispatch(parser, ptype):
    parser.parse_and_execute({"type": ptype, "key": "w"})
    assert parser._executor.calls == [(ptype, ("w",))]


@pytest.mark.parametrize("ptype", ["key_down", "key_up"])
@pytest.mark.parametrize("packet", [
    {"key": "W"},
    {"key": "escape"},
    {"key": 5},
    {"key": None},
    {},
])
def test_bad_held_key_packets_dropped(parser, ptype, packet):
    parser.parse_and_execute({"type": ptype, **packet})
    assert parser._executor.calls == []
