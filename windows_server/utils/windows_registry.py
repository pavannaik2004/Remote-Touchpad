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
import sys
from pathlib import Path

log = logging.getLogger(__name__)

# Registry path for user startup
STARTUP_REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Run"
APP_NAME = "RemoteTouchpad"


def _get_exe_path() -> str:
    """Get the path to the executable."""
    if getattr(sys, "frozen", False):
        # Running as PyInstaller exe
        return sys.executable
    else:
        # Running as script - should not happen in production but handle gracefully
        return sys.executable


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
        exe_path = _get_exe_path()
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH, 0, winreg.KEY_WRITE
        ) as key:
            winreg.SetValueEx(key, APP_NAME, 0, winreg.REG_SZ, exe_path)
        log.info("Enabled Windows startup: %s", exe_path)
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
