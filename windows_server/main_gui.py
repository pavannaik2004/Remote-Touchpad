# ─────────────────────────────────────────────
# main_gui.py  –  GUI application entry point
# ─────────────────────────────────────────────
"""
Remote Touchpad – Windows GUI Server

Launches the graphical control panel.
The panel owns the TCP server lifecycle (start / stop)
and displays logs, the local IP, and settings.

Usage
-----
  python main_gui.py          # launch GUI

Packaging
---------
  pyinstaller build.spec      # produces dist/RemoteTouchpad.exe
"""

from __future__ import annotations

import os
import sys

# ── Windowed-exe safety ───────────────────────────────────────────────────────
# In a PyInstaller console=False build sys.stdout / sys.stderr are None.
# tkinter's internal error handler writes to sys.stderr; if that is None it
# raises AttributeError which kills the process silently.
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

from gui.app import RemoteTouchpadApp


def main() -> None:
    app = RemoteTouchpadApp()
    app.mainloop()


if __name__ == "__main__":
    main()
