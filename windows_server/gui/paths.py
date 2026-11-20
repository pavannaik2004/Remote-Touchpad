"""Where the GUI keeps its files.

* Frozen (PyInstaller exe): ``%APPDATA%\\Remote Touchpad``. ``__file__`` points
  into a temp extraction dir that disappears on exit, and the exe directory
  may be read-only under Program Files. Falls back to the exe directory if
  AppData can't be created.
* From source: the ``windows_server/`` directory.
"""

from __future__ import annotations

import os
import sys

_FROZEN = getattr(sys, "frozen", False)
_SOURCE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _base_dir() -> str:
    if not _FROZEN:
        return _SOURCE_DIR
    appdata_dir = os.path.expandvars(r"%APPDATA%\Remote Touchpad")
    try:
        os.makedirs(appdata_dir, exist_ok=True)
        return appdata_dir
    except OSError:
        return os.path.dirname(sys.executable)


BASE_DIR = _base_dir()
SETTINGS_FILE = os.path.join(BASE_DIR, "settings.json")
TRUSTED_FILE = os.path.join(BASE_DIR, "trusted_devices.json")


def resource_path(name: str) -> str:
    """Path to a bundled read-only resource such as ``icon.png``."""
    root = getattr(sys, "_MEIPASS", _SOURCE_DIR) if _FROZEN else _SOURCE_DIR
    return os.path.join(root, name)
