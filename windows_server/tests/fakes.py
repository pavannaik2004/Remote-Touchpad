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


class FakeClipboard:
    """Stands in for ClipboardService: records (name, args) and never touches
    the real clipboard. ``get`` answers like the real one would."""

    def __init__(self):
        self.calls = []

    def get(self, session):
        self.calls.append(("get", (session,)))
        session.send({"type": "clipboard", "text": "pc text", "truncated": False})

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name, args))
        return record


class FakeFileReceiver:
    """Stands in for FileReceiver: records (name, args) and never touches the
    disk. Keeps the ``on_saved`` callback it was built with."""

    def __init__(self, **kwargs):
        self.calls = []
        self.on_saved = kwargs.get("on_saved")

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name, args))
        return record
