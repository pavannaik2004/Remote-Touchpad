"""Tests for the UDP discovery beacon format."""
from server.broadcast import BroadcastService


def test_beacon_includes_hostname():
    b = BroadcastService("10.0.0.5", 5000, server_name="MY-PC")
    assert b._message() == b"REMOTE_TOUCHPAD:10.0.0.5:5000:MY-PC"


def test_beacon_strips_colons_from_hostname():
    b = BroadcastService("10.0.0.5", 5000, server_name="A:B")
    assert b._message().endswith(b":AB")
    assert b._message().count(b":") == 3
