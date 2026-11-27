# -*- mode: python ; coding: utf-8 -*-
# ─────────────────────────────────────────────────────────────────────────────
# build.spec  –  PyInstaller packaging spec for RemoteTouchpad.exe
#
# Usage (run from the windows_server/ directory):
#   pip install -r requirements.txt
#   pyinstaller build.spec
#
# Output:
#   dist/RemoteTouchpad.exe   – single self-contained executable
#
# Flags summary:
#   --onefile    : bundle everything into a single .exe
#   uac_admin    : embed UAC manifest requesting administrator elevation
#   console=True : keep the console window (set False for silent bg release)
# ─────────────────────────────────────────────────────────────────────────────

import os

block_cipher = None

# Resolve the spec directory so paths work regardless of cwd
SPEC_DIR = os.path.dirname(os.path.abspath(SPEC))  # noqa: F821 (PyInstaller global)

a = Analysis(
    # Entry point
    scripts=[os.path.join(SPEC_DIR, "main_gui.py")],
    pathex=[SPEC_DIR],
    binaries=[],
    datas=[
        (os.path.join(SPEC_DIR, "icon.ico"), "."),
        (os.path.join(SPEC_DIR, "icon.png"), "."),
    ],
    hiddenimports=[
        # pyautogui pulls in several optional backends
        "pyautogui",
        "pyscreeze",
        "mouseinfo",
        # keyboard hooks into low-level Windows APIs
        "keyboard",
        # pywin32 – required by pyautogui on Windows
        "win32api",
        "win32con",
        "win32gui",
        # pywin32 – server/clipboard.py (Clipboard tab), imported lazily
        "win32clipboard",
        # Qt GUI (PySide6) and QR rendering
        "PySide6.QtCore",
        "PySide6.QtGui",
        "PySide6.QtWidgets",
        "PySide6.QtNetwork",
        "qrcode",
        "qrcode.image.pil",
        # WebSocket server – websockets uses lazy imports PyInstaller misses
        "websockets",
        "websockets.server",
        "websockets.client",
        "websockets.connection",
        "websockets.exceptions",
        "websockets.frames",
        "websockets.http11",
        "websockets.streams",
        "websockets.uri",
        "websockets.legacy",
        "websockets.legacy.server",
        "websockets.legacy.client",
        "websockets.legacy.protocol",
        "websockets.asyncio",
        "websockets.asyncio.server",
        "websockets.asyncio.client",
        "websockets.asyncio.connection",
        # broadcast
        "server.broadcast",
        # Pillow – for transparent PNG window icon
        "PIL",
        "PIL.Image",
        "PIL.ImageTk",
    ],
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[
        # Trim unused heavy packages to keep the .exe small
        "matplotlib",
        "numpy",
        "pandas",
        "scipy",
        # The GUI is PySide6 now; Tk is no longer used anywhere.
        "tkinter",
        # Qt modules this app never imports (each adds megabytes).
        "PySide6.QtWebEngineCore",
        "PySide6.QtWebEngineWidgets",
        "PySide6.QtWebEngineQuick",
        "PySide6.QtQml",
        "PySide6.QtQuick",
        "PySide6.QtQuickWidgets",
        "PySide6.Qt3DCore",
        "PySide6.Qt3DRender",
        "PySide6.QtMultimedia",
        "PySide6.QtPdf",
        "PySide6.QtCharts",
        "PySide6.QtDataVisualization",
        "PySide6.QtBluetooth",
        "PySide6.QtPositioning",
        "PySide6.QtSql",
        "PySide6.QtTest",
        "PySide6.QtDesigner",
    ],
    win_no_prefer_redirects=False,
    win_private_assemblies=False,
    cipher=block_cipher,
    noarchive=False,
)

pyz = PYZ(a.pure, a.zipped_data, cipher=block_cipher)  # noqa: F821

exe = EXE(  # noqa: F821
    pyz,
    a.scripts,
    a.binaries,
    a.zipfiles,
    a.datas,
    [],
    name="RemoteTouchpad",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,           # Compress with UPX if available (reduces file size)
    upx_exclude=[],
    runtime_tmpdir=None,

    # ── Window / console ───────────────────────────────────────────────────
    # False : the app has its own GUI console – no terminal window needed
    # Set to True temporarily if you need to debug startup crashes
    console=False,

    # ── UAC elevation ──────────────────────────────────────────────────────
    # Embeds uac_manifest.xml so Windows automatically prompts for admin
    # rights when the user double-clicks RemoteTouchpad.exe.
    uac_admin=True,
    manifest=os.path.join(SPEC_DIR, "uac_manifest.xml"),

    # ── Metadata ───────────────────────────────────────────────────────────
    icon=os.path.join(SPEC_DIR, "icon.ico"),
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,       # None = match host arch (x86_64 on modern Windows)
    codesign_identity=None,
    entitlements_file=None,
)
