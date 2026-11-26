"""Shared test doubles."""


class FakeExecutor:
    """Records every call as (name, args), or (name, args, kwargs) when
    keyword arguments are passed."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def record(*args, **kwargs):
            self.calls.append((name, args, kwargs) if kwargs else (name, args))
        return record


class FakeBroadcast:
    """Stands in for BroadcastService so tests never send UDP onto the LAN."""
    instances = []

    def __init__(self, server_ip, server_port, **_):
        self.ip, self.port, self.running = server_ip, server_port, False
        FakeBroadcast.instances.append(self)

    def start(self):
        self.running = True

    def stop(self):
        self.running = False
