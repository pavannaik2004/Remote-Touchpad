# ─────────────────────────────────────────────
# main_gui.py  –  GUI application entry point
# ─────────────────────────────────────────────
"""
Remote Touchpad – Windows GUI Server (PySide6)

Launches the control window and tray icon. The window owns the server
lifecycle (start / stop) and shows the pairing PIN, QR code, paired
devices, settings and logs.

Usage
-----
  python main_gui.py               # launch GUI
  python main_gui.py --minimized   # start hidden in the tray (used at Windows sign-in)

Packaging
---------
  pyinstaller build.spec      # produces dist/RemoteTouchpad.exe
"""

from __future__ import annotations

import os
import sys

# ── Windowed-exe safety ───────────────────────────────────────────────────────
# In a PyInstaller console=False build sys.stdout / sys.stderr are None.
# Anything that writes to sys.stderr (logging's error path, Python warnings)
# would raise AttributeError and kill the process silently.
# Redirect both streams to devnull so any unhandled noise is absorbed.
if sys.stdout is None:
    sys.stdout = open(os.devnull, "w")
if sys.stderr is None:
    sys.stderr = open(os.devnull, "w")

# Force line-buffered stdout so any early prints are visible in CLI mode
if hasattr(sys.stdout, "reconfigure"):
    try:
        sys.stdout.reconfigure(line_buffering=True)
    except Exception:
        pass

from gui.application import run  # noqa: E402


def main() -> None:
    sys.exit(run(sys.argv))


if __name__ == "__main__":
    main()
