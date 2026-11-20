# ─────────────────────────────────────────────────────────────────────────────
# utils/windows_registry.py  –  Windows registry operations
# ─────────────────────────────────────────────────────────────────────────────
"""
Windows Registry utilities for managing application startup.
Handles adding/removing the app from Windows startup registry.
"""

from __future__ import annotations

import winreg
import logging
import os
import sys
from pathlib import Path

log = logging.getLogger(__name__)

# Registry path for user startup
STARTUP_REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Run"
APP_NAME = "RemoteTouchpad"


def startup_command() -> str:
    """The command line written to the Run key.

    Always carries ``--minimized`` so a launch at sign-in starts hidden in
    the tray. From source it runs ``main_gui.py`` with ``pythonw.exe`` (no
    console window) when one sits beside the current interpreter.
    """
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}" --minimized'
    exe_dir = os.path.dirname(sys.executable)
    pythonw = os.path.join(exe_dir, "pythonw.exe")
    interpreter = pythonw if os.path.exists(pythonw) else sys.executable
    script = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "main_gui.py"
    )
    return f'"{interpreter}" "{script}" --minimized'


def is_startup_enabled() -> bool:
    """
    Check if the app is registered to launch on Windows startup.
    
    Returns:
        True if registered, False otherwise.
    """
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH) as key:
            try:
                _, _ = winreg.QueryValueEx(key, APP_NAME)
                return True
            except FileNotFoundError:
                return False
    except Exception as exc:
        log.warning("Failed to check startup registry: %s", exc)
        return False


def enable_startup() -> bool:
    """
    Register the app to launch on Windows startup.
    
    Returns:
        True if successful, False otherwise.
    """
    try:
        command = startup_command()
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH, 0, winreg.KEY_WRITE
        ) as key:
            winreg.SetValueEx(key, APP_NAME, 0, winreg.REG_SZ, command)
        log.info("Enabled Windows startup: %s", command)
        return True
    except Exception as exc:
        log.error("Failed to enable startup: %s", exc)
        return False


def disable_startup() -> bool:
    """
    Unregister the app from Windows startup.
    
    Returns:
        True if successful, False otherwise.
    """
    try:
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH, 0, winreg.KEY_WRITE
        ) as key:
            try:
                winreg.DeleteValue(key, APP_NAME)
                log.info("Disabled Windows startup")
                return True
            except FileNotFoundError:
                # Already not registered
                return True
    except Exception as exc:
        log.error("Failed to disable startup: %s", exc)
        return False
