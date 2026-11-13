"""Shared test doubles."""


class FakeExecutor:
    """Records every call as (name, args)."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name, args))
        return record
