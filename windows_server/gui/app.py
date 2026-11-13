# ─────────────────────────────────────────────────────────────────
# gui/app.py  –  Material Design 3-inspired GUI window
# ─────────────────────────────────────────────────────────────────
from __future__ import annotations

import json
import logging
import os
import socket
import sys
import threading
import tkinter as tk
from tkinter import messagebox, ttk
from typing import Optional

import config
from gui.log_handler import TkLogHandler
from server.action_executor import ActionExecutor
from server.auth import Authenticator, PinManager, TrustedDeviceStore
from server.broadcast import BroadcastService
from server.command_parser import CommandParser
from server.ws_server import WebSocketServerThread
from utils.logger import get_logger
from utils.windows_registry import is_startup_enabled, enable_startup, disable_startup

# ── Settings file ─────────────────────────────────────────────────────────────
# In a PyInstaller exe __file__ points to a temp extraction dir that disappears
# on exit.  Use AppData for installed apps, or exe directory for portable.
if getattr(sys, "frozen", False):
    # Running as PyInstaller .exe
    # First try AppData (user folder for installed apps)
    appdata_dir = os.path.expandvars(r"%APPDATA%\Remote Touchpad")
    exe_dir = os.path.dirname(sys.executable)
    
    # Use AppData if we can write to it, otherwise use exe directory
    try:
        os.makedirs(appdata_dir, exist_ok=True)
        _BASE_DIR = appdata_dir
    except (OSError, Exception):
        # Fall back to exe directory if AppData isn't writable
        _BASE_DIR = exe_dir
else:
    # Running as Python script
    _BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

SETTINGS_FILE = os.path.join(_BASE_DIR, "settings.json")
TRUSTED_FILE  = os.path.join(_BASE_DIR, "trusted_devices.json")

# ── Material Design 3 – Dark colour tokens ────────────────────────────────────
M3 = {
    "bg":                "#141218",
    "surface":           "#1C1B1F",
    "surface_container": "#211F26",
    "surface_high":      "#2B2930",
    "surface_highest":   "#36343B",
    "primary":           "#D0BCFF",
    "on_primary":        "#381E72",
    "primary_container": "#4F378B",
    "on_primary_cont":   "#EADDFF",
    "secondary":         "#CCC2DC",
    "secondary_cont":    "#4A4458",
    "on_secondary_cont": "#E8DEF8",
    "green":             "#6DD58C",
    "on_green":          "#003919",
    "green_cont":        "#1B5330",
    "error":             "#F2B8B5",
    "error_cont":        "#8C1D18",
    "on_surface":        "#E6E1E5",
    "on_surface_var":    "#CAC4D0",
    "outline":           "#938F99",
    "outline_var":       "#49454F",
}

FONT_TITLE   = ("Segoe UI Semibold", 13)
FONT_LABEL   = ("Segoe UI", 10)
FONT_LABEL_S = ("Segoe UI", 9)
FONT_MONO    = ("Consolas", 9)
FONT_IP      = ("Consolas", 26, "bold")
FONT_PORT    = ("Consolas", 14)
FONT_BTN     = ("Segoe UI Semibold", 11)
FONT_CHIP    = ("Segoe UI", 9, "bold")

WIN_W, WIN_H = 900, 860


# ── Helpers ───────────────────────────────────────────────────────────────────

def _get_local_ip() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


def _load_settings() -> dict:
    defaults = {"port": config.PORT, "sensitivity": 1.0, "auto_start": False}
    try:
        if os.path.exists(SETTINGS_FILE):
            with open(SETTINGS_FILE) as f:
                defaults.update(json.load(f))
    except Exception:
        pass
    return defaults


def _save_settings(data: dict) -> None:
    try:
        with open(SETTINGS_FILE, "w") as f:
            json.dump(data, f, indent=2)
    except Exception:
        pass


def _rounded_rect(canvas: tk.Canvas, x1: int, y1: int, x2: int, y2: int,
                  r: int = 12, **kw) -> None:
    """Draw a filled rounded rectangle on a Canvas."""
    canvas.create_arc(x1,     y1,     x1+2*r, y1+2*r, start=90,  extent=90,  style="pieslice", **kw)
    canvas.create_arc(x2-2*r, y1,     x2,     y1+2*r, start=0,   extent=90,  style="pieslice", **kw)
    canvas.create_arc(x1,     y2-2*r, x1+2*r, y2,     start=180, extent=90,  style="pieslice", **kw)
    canvas.create_arc(x2-2*r, y2-2*r, x2,     y2,     start=270, extent=90,  style="pieslice", **kw)
    canvas.create_rectangle(x1+r, y1,   x2-r, y2,   **kw)
    canvas.create_rectangle(x1,   y1+r, x2,   y2-r, **kw)


# ── Rounded card ──────────────────────────────────────────────────────────────

class Card(tk.Canvas):
    """Canvas that draws a filled rounded-rectangle background."""

    def __init__(self, parent, radius: int = 14,
                 bg_color: str = M3["surface_container"], **kw):
        super().__init__(parent, bg=M3["bg"], highlightthickness=0, **kw)
        self._r   = radius
        self._col = bg_color
        self.bind("<Configure>", self._redraw)

    def _redraw(self, _=None) -> None:
        self.delete("bg_rect")
        w, h = self.winfo_width(), self.winfo_height()
        if w < 4 or h < 4:
            return
        _rounded_rect(self, 2, 2, w-2, h-2, self._r,
                      fill=self._col, outline="", tags=("bg_rect",))
        self.tag_lower("bg_rect")


# ── Toggle button ─────────────────────────────────────────────────────────────

class ToggleButton(tk.Canvas):
    """
    A single pill-shaped button that switches between two visual states.
    Calls command(True) when turned ON, command(False) when turned OFF.
    """

    def __init__(self, parent,
                 label_off: str = "▶   Start Server",
                 label_on:  str = "■   Stop Server",
                 color_off: str = M3["primary_container"],
                 color_on:  str = M3["error_cont"],
                 text_off:  str = M3["on_primary_cont"],
                 text_on:   str = M3["error"],
                 command=None,
                 width: int = 240, height: int = 52,
                 radius: int = 26, **kw):
        super().__init__(parent, width=width, height=height,
                         bg=M3["bg"], highlightthickness=0, cursor="hand2", **kw)
        self._lo, self._ln  = label_off, label_on
        self._co, self._cn  = color_off, color_on
        self._to, self._tn  = text_off, text_on
        self._cmd           = command
        self._r             = radius
        self._state         = False
        self._hover         = False

        self.bind("<Configure>", lambda _: self._draw())
        self.bind("<Enter>",         lambda _: self._set_hover(True))
        self.bind("<Leave>",         lambda _: self._set_hover(False))
        self.bind("<ButtonPress-1>", self._on_press)

    def _draw(self) -> None:
        self.delete("all")
        w = max(self.winfo_width(),  int(self["width"]))
        h = max(self.winfo_height(), int(self["height"]))
        bg = self._cn if self._state else self._co
        fg = self._tn if self._state else self._to
        lb = self._ln if self._state else self._lo

        if self._hover:
            _rounded_rect(self, 0, 0, w, h, self._r,
                          fill=M3["surface_highest"], outline="")
        _rounded_rect(self, 1, 1, w-1, h-1, self._r, fill=bg, outline="")
        self.create_text(w//2, h//2, text=lb, fill=fg, font=FONT_BTN)

    def _set_hover(self, on: bool) -> None:
        self._hover = on
        self._draw()

    def _on_press(self, _) -> None:
        self._state = not self._state
        self._draw()
        if self._cmd:
            self._cmd(self._state)

    def set_state(self, state: bool) -> None:
        self._state = state
        self._draw()


# ── Status chip ───────────────────────────────────────────────────────────────

class StatusChip(tk.Canvas):
    _W, _H = 112, 26

    def __init__(self, parent, **kw):
        super().__init__(parent, width=self._W, height=self._H,
                         bg=M3["bg"], highlightthickness=0, **kw)
        self._running_state = False
        self.bind("<Configure>", lambda _: self._draw(self._running_state))

    def _draw(self, running: bool) -> None:
        self.delete("all")
        bg  = M3["green_cont"]     if running else M3["surface_highest"]
        fg  = M3["green"]          if running else M3["on_surface_var"]
        dot = M3["green"]          if running else M3["outline"]
        lbl = "   Running"         if running else "   Stopped"
        _rounded_rect(self, 0, 0, self._W, self._H, 13, fill=bg, outline="")
        self.create_oval(10, 8, 18, 18, fill=dot, outline="")
        self.create_text(62, 13, text=lbl, fill=fg, font=FONT_CHIP, anchor=tk.CENTER)

    def set_running(self, running: bool) -> None:
        self._running_state = running
        self._draw(running)


# ── Broadcast badge ───────────────────────────────────────────────────────────

class DiscoveryBadge(tk.Canvas):
    def __init__(self, parent, width: int = 540, **kw):
        super().__init__(parent, width=width, height=32,
                         bg=M3["bg"], highlightthickness=0, **kw)
        self._bw     = width   # badge width (self._w is reserved by tkinter)
        self._active = False
        self.bind("<Configure>", lambda _: self._draw(self._active))

    def _draw(self, active: bool) -> None:
        self.delete("all")
        w = max(self.winfo_width(), self._bw)
        bg  = M3["green_cont"]   if active else M3["surface_highest"]
        fg  = M3["green"]        if active else M3["on_surface_var"]
        txt = (f"  📡   Broadcasting on UDP :{config.BROADCAST_PORT}  —  "
               "mobile app can auto-scan to find this server"
               if active else
               f"  📡   LAN Discovery broadcast inactive")
        _rounded_rect(self, 0, 0, w, 32, 10, fill=bg, outline="")
        self.create_text(12, 16, text=txt, fill=fg,
                         font=("Segoe UI", 9), anchor=tk.W)

    def set_active(self, active: bool) -> None:
        self._active = active
        self._draw(active)


# ── Main Application ──────────────────────────────────────────────────────────

class RemoteTouchpadApp(tk.Tk):
    def __init__(self) -> None:
        super().__init__()
        self._settings   = _load_settings()
        self._manager:   Optional[WebSocketServerThread] = None
        self._executor:  Optional[ActionExecutor]        = None
        self._broadcast: Optional[BroadcastService]      = None
        self._running    = False
        self._local_ip   = _get_local_ip()
        self._startup_enabled = is_startup_enabled()

        # Pairing state outlives server restarts; the PIN rotates on each start.
        self._trusted = TrustedDeviceStore(TRUSTED_FILE)
        self._pins    = PinManager()
        self._auth    = Authenticator(self._trusted, self._pins)
        self._shown_pin = ""

        self._build_window()
        self._build_ui()
        self._attach_log_handler()

        self.log = get_logger("GUI")
        self.log.info("Remote Touchpad ready.  Local IP: %s", self._local_ip)
        self.log.info("Default port: %d  |  Discovery UDP: %d",
                      self._settings["port"], config.BROADCAST_PORT)
        self.log.info("Settings file: %s", SETTINGS_FILE)
        self.log.info("Trusted devices: %d (%s)", len(self._trusted.all()), TRUSTED_FILE)
        self._poll_pin()
        
        # Log auto-start status
        auto_start_enabled = self._settings.get("auto_start", False)
        self.log.info("Auto-start server: %s", "ENABLED" if auto_start_enabled else "DISABLED")
        if not auto_start_enabled:
            self.log.info("To enable: Settings → Check 'Auto-start server on launch' → Save Settings")

        self.protocol("WM_DELETE_WINDOW", self._on_close)
        
        # Schedule auto-start after UI is fully initialized
        if auto_start_enabled:
            self.after(800, self._auto_start_server)

    # ── Window chrome ─────────────────────────────────────────────────────────

    # ── Exception reporting ───────────────────────────────────────────────────

    def report_callback_exception(self, exc_type, exc_value, exc_tb) -> None:  # type: ignore[override]
        """Override tkinter's default handler so errors show a dialog instead
        of writing to stderr (which is None in a windowed exe)."""
        import traceback as _tb
        msg = "".join(_tb.format_exception(exc_type, exc_value, exc_tb))
        try:
            self.log.error("Unhandled exception:\n%s", msg)
        except Exception:
            pass
        messagebox.showerror("Unexpected Error", msg)

    def _build_window(self) -> None:
        self.title("Remote Touchpad")
        # Set window / taskbar icon using transparent PNG via PIL ImageTk
        try:
            from PIL import Image, ImageTk
            if getattr(sys, "frozen", False):
                _icon_path = os.path.join(sys._MEIPASS, "icon.png")  # type: ignore[attr-defined]
            else:
                _icon_path = os.path.join(
                    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    "icon.png",
                )
            _img = Image.open(_icon_path).convert("RGBA")
            self._app_icon = ImageTk.PhotoImage(_img)  # keep reference alive
            self.iconphoto(True, self._app_icon)
        except Exception:
            pass
        self.configure(bg=M3["bg"])
        self.resizable(True, True)
        self.minsize(680, 620)
        self.update_idletasks()
        sw, sh = self.winfo_screenwidth(), self.winfo_screenheight()
        self.geometry(f"{WIN_W}x{WIN_H}+{(sw-WIN_W)//2}+{(sh-WIN_H)//2}")
        # Color the Windows title bar to match the app background using DWM API
        try:
            import ctypes, ctypes.wintypes
            DWMWA_CAPTION_COLOR = 35
            DWMWA_TEXT_COLOR    = 36
            def _hex_to_colorref(hex_color: str) -> int:
                # COLORREF is 0x00BBGGRR
                h = hex_color.lstrip("#")
                r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
                return (b << 16) | (g << 8) | r
            hwnd = ctypes.windll.user32.GetParent(self.winfo_id())
            bg_colorref   = ctypes.wintypes.DWORD(_hex_to_colorref(M3["bg"]))
            text_colorref = ctypes.wintypes.DWORD(_hex_to_colorref(M3["on_surface"]))
            ctypes.windll.dwmapi.DwmSetWindowAttribute(
                hwnd, DWMWA_CAPTION_COLOR,
                ctypes.byref(bg_colorref), ctypes.sizeof(bg_colorref))
            ctypes.windll.dwmapi.DwmSetWindowAttribute(
                hwnd, DWMWA_TEXT_COLOR,
                ctypes.byref(text_colorref), ctypes.sizeof(text_colorref))
        except Exception:
            pass
        # Let the single outer column/row stretch so the window fills on resize
        self.columnconfigure(0, weight=1)
        self.rowconfigure(0, weight=1)

        s = ttk.Style(self)
        s.theme_use("clam")
        s.configure(".", background=M3["bg"], foreground=M3["on_surface"],
                    fieldbackground=M3["surface_container"],
                    troughcolor=M3["surface_container"], font=FONT_LABEL)
        s.configure("TFrame",      background=M3["bg"])
        s.configure("TLabel",      background=M3["bg"], foreground=M3["on_surface"])
        s.configure("Dim.TLabel",  background=M3["bg"], foreground=M3["on_surface_var"],
                    font=FONT_LABEL_S)
        s.configure("TCheckbutton", background=M3["surface_container"],
                    foreground=M3["on_surface"], font=FONT_LABEL,
                    selectcolor=M3["primary_container"])
        s.configure("TScale", background=M3["surface_container"],
                    troughcolor=M3["surface_highest"], sliderlength=18, sliderrelief="flat")
        s.configure("TEntry", fieldbackground=M3["surface_highest"],
                    foreground=M3["on_surface"], insertcolor=M3["on_surface"],
                    bordercolor=M3["outline_var"], font=FONT_LABEL)
        s.map("TEntry", bordercolor=[("focus", M3["primary"])])
        s.configure("TScrollbar", background=M3["surface_high"],
                    troughcolor=M3["surface_container"], arrowcolor=M3["on_surface_var"])

    # ── Layout ────────────────────────────────────────────────────────────────

    def _build_ui(self) -> None:
        f = ttk.Frame(self)
        f.pack(fill=tk.BOTH, expand=True, padx=20, pady=16)

        self._build_header(f)
        self._gap(f, 14)
        self._build_ip_card(f)
        self._gap(f, 14)
        self._build_toggle(f)
        self._gap(f, 10)
        self._build_badge(f)
        self._gap(f, 14)
        self._build_console(f)
        self._gap(f, 14)
        self._build_settings(f)

    # ─ Header ─────────────────────────────────────────────────────────────────

    def _build_header(self, p) -> None:
        row = ttk.Frame(p)
        row.pack(fill=tk.X)

        logo = tk.Canvas(row, width=40, height=40, bg=M3["bg"], highlightthickness=0)
        logo.pack(side=tk.LEFT, padx=(0, 12))
        logo.create_oval(2, 2, 38, 38, fill=M3["primary_container"], outline="")
        logo.create_text(20, 20, text="🖱", font=("Segoe UI", 15))

        col = ttk.Frame(row)
        col.pack(side=tk.LEFT)
        tk.Label(col, text="Remote Touchpad", bg=M3["bg"],
                 fg=M3["on_surface"], font=FONT_TITLE).pack(anchor=tk.W)
        tk.Label(col, text="Windows Server  ·  v1.0",
                 bg=M3["bg"], fg=M3["on_surface_var"], font=FONT_LABEL_S).pack(anchor=tk.W)

        self._chip = StatusChip(row)
        self._chip.pack(side=tk.RIGHT, pady=5)

    # ─ IP card ────────────────────────────────────────────────────────────────

    def _build_ip_card(self, p) -> None:
        card = Card(p, height=124, bg_color=M3["surface_container"])
        card.pack(fill=tk.X)

        inner = tk.Frame(card, bg=M3["surface_container"])
        inner.place(relx=0, rely=0, relwidth=1, relheight=1)

        left = tk.Frame(inner, bg=M3["surface_container"])
        left.pack(side=tk.LEFT, fill=tk.BOTH, expand=True, padx=20, pady=14)

        tk.Label(left, text="CONNECT FROM MOBILE APP",
                 bg=M3["surface_container"], fg=M3["on_surface_var"],
                 font=("Segoe UI", 8, "bold")).pack(anchor=tk.W)

        ip_row = tk.Frame(left, bg=M3["surface_container"])
        ip_row.pack(anchor=tk.W, pady=(4, 0))

        self._ip_lbl = tk.Label(ip_row, text=self._local_ip,
                                 bg=M3["surface_container"],
                                 fg=M3["primary"], font=FONT_IP)
        self._ip_lbl.pack(side=tk.LEFT)

        tk.Label(ip_row, text=" : ",
                 bg=M3["surface_container"], fg=M3["on_surface_var"],
                 font=FONT_PORT).pack(side=tk.LEFT)

        self._port_lbl = tk.Label(ip_row,
                                   text=str(self._settings["port"]),
                                   bg=M3["surface_container"],
                                   fg=M3["secondary"], font=FONT_PORT)
        self._port_lbl.pack(side=tk.LEFT)

        # PIN row: the number a NEW phone must type once to pair.
        pin_row = tk.Frame(left, bg=M3["surface_container"])
        pin_row.pack(anchor=tk.W, pady=(6, 0))
        tk.Label(pin_row, text="PIN ", bg=M3["surface_container"],
                 fg=M3["on_surface_var"], font=("Segoe UI", 8, "bold")).pack(side=tk.LEFT)
        self._pin_lbl = tk.Label(pin_row, text="", bg=M3["surface_container"],
                                 fg=M3["primary"], font=FONT_PORT)
        self._pin_lbl.pack(side=tk.LEFT, padx=(0, 16))
        for text, cmd in (("New PIN", self._regen_pin),
                          ("Forget devices", self._forget_devices)):
            lnk = tk.Label(pin_row, text=text, bg=M3["surface_container"],
                           fg=M3["secondary"], font=FONT_LABEL_S, cursor="hand2")
            lnk.pack(side=tk.LEFT, padx=(0, 12))
            lnk.bind("<Button-1>", lambda _e, c=cmd: c())

        # Copy button
        self._copy_c = tk.Canvas(inner, width=66, height=32,
                                  bg=M3["surface_container"], highlightthickness=0,
                                  cursor="hand2")
        self._copy_c.pack(side=tk.RIGHT, padx=20, anchor=tk.CENTER)
        self._draw_copy_btn(False)
        self._copy_c.bind("<ButtonPress-1>", lambda _: self._copy_ip())
        self._copy_c.bind("<Enter>",  lambda _: self._draw_copy_btn(True))
        self._copy_c.bind("<Leave>",  lambda _: self._draw_copy_btn(False))

    def _draw_copy_btn(self, hover: bool) -> None:
        c = self._copy_c
        c.delete("all")
        bg = M3["primary_container"] if hover else M3["surface_highest"]
        fg = M3["on_primary_cont"]   if hover else M3["primary"]
        _rounded_rect(c, 0, 0, 66, 32, 8, fill=bg, outline="")
        c.create_text(33, 16, text="Copy", fill=fg, font=FONT_LABEL_S)

    # ─ Toggle button ──────────────────────────────────────────────────────────

    def _build_toggle(self, p) -> None:
        self._toggle = ToggleButton(
            p,
            label_off="▶   Start Server",
            label_on= "■   Stop Server",
            color_off=M3["primary_container"],
            color_on= M3["error_cont"],
            text_off= M3["on_primary_cont"],
            text_on=  M3["error"],
            command=  self._toggle_server,
            width=WIN_W - 40, height=54, radius=27,
        )
        self._toggle.pack(fill=tk.X)

    # ─ Discovery badge ────────────────────────────────────────────────────────

    def _build_badge(self, p) -> None:
        self._badge = DiscoveryBadge(p, width=WIN_W - 40)
        self._badge.pack(fill=tk.X)

    # ─ Console ────────────────────────────────────────────────────────────────

    def _build_console(self, p) -> None:
        hdr = tk.Frame(p, bg=M3["bg"])
        hdr.pack(fill=tk.X, pady=(0, 6))

        tk.Label(hdr, text="CONSOLE", bg=M3["bg"],
                 fg=M3["on_surface_var"], font=("Segoe UI", 8, "bold")).pack(side=tk.LEFT)

        clr = tk.Label(hdr, text="Clear", bg=M3["bg"],
                        fg=M3["outline"], font=FONT_LABEL_S, cursor="hand2")
        clr.pack(side=tk.RIGHT)
        clr.bind("<ButtonPress-1>", lambda _: self._clear_console())
        clr.bind("<Enter>", lambda _: clr.configure(fg=M3["on_surface"]))
        clr.bind("<Leave>", lambda _: clr.configure(fg=M3["outline"]))

        # Console takes all remaining vertical space when window is resized
        wrap = Card(p, radius=12, bg_color=M3["surface_container"])
        wrap.pack(fill=tk.BOTH, expand=True)

        inner = tk.Frame(wrap, bg=M3["surface_container"])
        inner.place(relx=0, rely=0, relwidth=1, relheight=1)

        self._console = tk.Text(
            inner,
            bg=M3["surface_container"], fg=M3["on_surface"],
            font=FONT_MONO, state=tk.DISABLED, wrap=tk.NONE,
            relief="flat", borderwidth=0,
            insertbackground=M3["on_surface"],
            selectbackground=M3["surface_highest"],
            padx=8, pady=6,
        )
        vs = ttk.Scrollbar(inner, orient=tk.VERTICAL,   command=self._console.yview)
        hs = ttk.Scrollbar(inner, orient=tk.HORIZONTAL, command=self._console.xview)
        self._console.configure(yscrollcommand=vs.set, xscrollcommand=hs.set)
        vs.pack(side=tk.RIGHT,  fill=tk.Y)
        hs.pack(side=tk.BOTTOM, fill=tk.X)
        self._console.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)

    # ─ Settings ───────────────────────────────────────────────────────────────

    def _build_settings(self, p) -> None:
        hdr_lbl = tk.Label(p, text="⚙  Settings", bg=M3["bg"],
                            fg=M3["on_surface_var"],
                            font=("Segoe UI", 9, "bold"), cursor="hand2")
        hdr_lbl.pack(anchor=tk.W)
        hdr_lbl.bind("<ButtonPress-1>", lambda _: self._toggle_settings())
        hdr_lbl.bind("<Enter>", lambda _: hdr_lbl.configure(fg=M3["on_surface"]))
        hdr_lbl.bind("<Leave>", lambda _: hdr_lbl.configure(fg=M3["on_surface_var"]))

        self._settings_open = False
        self._settings_card = Card(p, radius=12, bg_color=M3["surface_container"])

        inner = tk.Frame(self._settings_card, bg=M3["surface_container"])
        inner.place(relx=0, rely=0, relwidth=1, relheight=1)

        grid = tk.Frame(inner, bg=M3["surface_container"])
        grid.pack(fill=tk.X, padx=18, pady=14)
        grid.columnconfigure(1, weight=1)

        # Port
        tk.Label(grid, text="Port", bg=M3["surface_container"],
                 fg=M3["on_surface_var"], font=FONT_LABEL_S).grid(
            row=0, column=0, sticky=tk.W, padx=(0, 16), pady=5)
        self._port_var = tk.StringVar(value=str(self._settings["port"]))
        ttk.Entry(grid, textvariable=self._port_var, width=8).grid(
            row=0, column=1, sticky=tk.W, pady=5)

        # Sensitivity
        tk.Label(grid, text="Mouse Sensitivity", bg=M3["surface_container"],
                 fg=M3["on_surface_var"], font=FONT_LABEL_S).grid(
            row=1, column=0, sticky=tk.W, padx=(0, 16), pady=5)
        sr = tk.Frame(grid, bg=M3["surface_container"])
        sr.grid(row=1, column=1, sticky=tk.EW, pady=5)
        self._sens_var = tk.DoubleVar(value=self._settings["sensitivity"])
        ttk.Scale(sr, from_=0.2, to=3.0, variable=self._sens_var,
                  orient=tk.HORIZONTAL, length=160,
                  command=self._on_sens_change).pack(side=tk.LEFT)
        self._sens_lbl = tk.Label(sr, text=f"{self._settings['sensitivity']:.1f}",
                                   bg=M3["surface_container"],
                                   fg=M3["on_surface"], font=FONT_LABEL_S, width=4)
        self._sens_lbl.pack(side=tk.LEFT, padx=(8, 0))

        # Auto-start server
        self._autostart_var = tk.BooleanVar(value=self._settings.get("auto_start", False))
        ttk.Checkbutton(grid, text="Auto-start server on launch",
                         variable=self._autostart_var).grid(
            row=2, column=0, columnspan=2, sticky=tk.W, pady=5)

        # Launch on Windows startup
        self._startup_var = tk.BooleanVar(value=self._startup_enabled)
        ttk.Checkbutton(grid, text="Launch on Windows startup",
                         variable=self._startup_var).grid(
            row=3, column=0, columnspan=2, sticky=tk.W, pady=5)

        # Save button
        sv = tk.Canvas(inner, width=120, height=34,
                        bg=M3["surface_container"], highlightthickness=0,
                        cursor="hand2")
        sv.pack(anchor=tk.E, padx=18, pady=(0, 14))
        self._draw_save_btn(sv, False)
        sv.bind("<ButtonPress-1>", lambda _: self._save_settings_ui())
        sv.bind("<Enter>",  lambda _: self._draw_save_btn(sv, True))
        sv.bind("<Leave>",  lambda _: self._draw_save_btn(sv, False))

    def _draw_save_btn(self, c: tk.Canvas, hover: bool) -> None:
        c.delete("all")
        bg = M3["primary"]          if hover else M3["primary_container"]
        fg = M3["on_primary"]       if hover else M3["on_primary_cont"]
        _rounded_rect(c, 0, 0, 120, 34, 8, fill=bg, outline="")
        c.create_text(60, 17, text="Save Settings", fill=fg, font=FONT_LABEL_S)

    def _toggle_settings(self) -> None:
        if self._settings_open:
            self._settings_card.pack_forget()
        else:
            self._settings_card.pack(fill=tk.X, pady=(6, 0))
        self._settings_open = not self._settings_open

    # ── Logging ───────────────────────────────────────────────────────────────

    def _attach_log_handler(self) -> None:
        fmt = logging.Formatter(
            fmt="[%(asctime)s]  %(levelname)-8s  %(name)s › %(message)s",
            datefmt="%H:%M:%S",
        )
        h = TkLogHandler(self._console)   # level=INFO set inside TkLogHandler
        h.setFormatter(fmt)
        root = logging.getLogger()
        root.setLevel(logging.DEBUG)      # root captures everything; handler filters to INFO+
        root.addHandler(h)

    # ── Server toggle ─────────────────────────────────────────────────────────

    def _toggle_server(self, want_running: bool) -> None:
        if want_running:
            self._start_server()
        else:
            self._stop_server()

    def _auto_start_server(self) -> None:
        """Auto-start server during initialization (safe version)."""
        try:
            if not self._running:
                self.log.info("Auto-starting server...")
                self._start_server(show_errors=False)
                # Give it a moment to start, then verify
                self.after(500, self._verify_auto_start)
        except Exception as exc:
            import traceback
            self.log.error("Exception during auto-start: %s", str(exc))
            self.log.error("Details: %s", traceback.format_exc())
    
    def _verify_auto_start(self) -> None:
        """Verify auto-start succeeded."""
        if self._running:
            self.log.info("✓ Server auto-started successfully")
        else:
            self.log.warning("✗ Auto-start failed - server did not start")
            self.log.info("Try starting manually with the Start Server button")

    def _start_server(self, show_errors: bool = True) -> None:
        if self._running:
            self.log.info("Server already running, skipping start")
            return

        port = self._get_validated_port(silent=not show_errors)
        if port is None:
            self.log.error("Invalid port configuration - check Settings")
            if show_errors and hasattr(self, '_toggle'):
                self._toggle.set_state(False)
            return
        
        self.log.info("Initializing server on port %d...", port)

        try:
            self._executor = ActionExecutor()
            self._executor.sensitivity = round(self._sens_var.get(), 2)
            parser = CommandParser(self._executor)
            self._pins.regenerate()
            self._manager = WebSocketServerThread(
                parser, self._auth, host=config.HOST, port=port)
            self._broadcast = BroadcastService(server_ip=self._local_ip, server_port=port)
            self.log.info("Server components ready, starting threads...")
        except Exception as exc:
            import traceback as _tb
            if show_errors:
                if hasattr(self, '_toggle'):
                    self._toggle.set_state(False)
                messagebox.showerror(
                    "Failed to Start Server",
                    f"{type(exc).__name__}: {exc}\n\n{_tb.format_exc()}"
                )
            else:
                self.log.error("Failed to start server: %s", exc)
            return

        # Wrap server thread so bind/listen errors are reported back to the GUI
        def _server_target() -> None:
            try:
                self._manager.start()
            except Exception as exc:
                self.after(0, self._on_server_error, str(exc))

        threading.Thread(target=_server_target, daemon=True, name="ServerThread").start()
        self._broadcast.start()

        self._running = True
        self._chip.set_running(True)
        self._badge.set_active(True)
        self._port_lbl.configure(text=str(port))
        
        # Update toggle button if it exists (during auto-start it may not be created yet)
        if hasattr(self, '_toggle'):
            self._toggle.set_state(True)

        self.log.info("━" * 52)
        self.log.info("  Server started  →  %s : %d", self._local_ip, port)
        self.log.info("  Open your mobile app and tap 'Scan' or enter the IP above")
        self.log.info("  Broadcasting beacon on UDP port %d every %.0fs",
                      config.BROADCAST_PORT, config.BROADCAST_INTERVAL)
        self.log.info("━" * 52)

    def _on_server_error(self, msg: str) -> None:
        """Called on the main thread when the server thread fails (e.g. port in use)."""
        if self._running:
            self._running = False
            self._chip.set_running(False)
            self._badge.set_active(False)
            self._toggle.set_state(False)
            if self._broadcast:
                self._broadcast.stop()
        self.log.error("Server error: %s", msg)
        messagebox.showerror("Server Error", msg)

    def _stop_server(self) -> None:
        if not self._running:
            return
        if self._manager:
            self._manager.stop()
        if self._broadcast:
            self._broadcast.stop()
        # _manager.stop() only schedules the asyncio loop to shut down via
        # call_soon_threadsafe and returns immediately — the WebSocket close
        # handshake (and the release_all() it triggers in _handle_connection's
        # finally block) is a network round trip away on the server thread.
        # If the process exits before that round trip completes (e.g. the GUI
        # window closing right after this), a held Ctrl or mouse button never
        # gets released. Release and shut down synchronously here so every
        # stop path — manual Stop, and window close via _on_close — is safe.
        if self._executor:
            try:
                self._executor.release_all()
                self._executor.shutdown()
            except Exception as exc:
                self.log.error("Error releasing executor on stop: %s", exc)
            self._executor = None
        self._running = False
        self._chip.set_running(False)
        self._badge.set_active(False)
        self.log.info("Server stopped.")

    # ── UI actions ────────────────────────────────────────────────────────────

    def _copy_ip(self) -> None:
        text = f"{self._local_ip}:{self._port_var.get().strip()}"
        self.clipboard_clear()
        self.clipboard_append(text)
        self.log.info("Copied to clipboard: %s", text)

    # ── Pairing ──────────────────────────────────────────────────────────────

    def _poll_pin(self) -> None:
        """Refresh the PIN label. The PIN rotates on the server thread after a
        successful pairing, so it is polled here rather than pushed — Tk must
        never be touched from another thread."""
        pin = self._pins.pin
        if pin != self._shown_pin:
            self._shown_pin = pin
            self._pin_lbl.configure(text=f"{pin[:3]} {pin[3:]}")
        self.after(500, self._poll_pin)

    def _regen_pin(self) -> None:
        self._pins.regenerate()
        self.log.info("New pairing PIN generated")

    def _forget_devices(self) -> None:
        if not messagebox.askyesno(
            "Forget devices",
            "Forget every paired phone?\n\n"
            "Connected phones are disconnected and must enter the PIN again.",
        ):
            return
        self._trusted.clear()
        if self._manager and self._running:
            self._manager.disconnect_all()
        self.log.info("All trusted devices forgotten")

    def _clear_console(self) -> None:
        self._console.configure(state=tk.NORMAL)
        self._console.delete("1.0", tk.END)
        self._console.configure(state=tk.DISABLED)

    def _on_sens_change(self, val: str) -> None:
        v = round(float(val), 1)
        self._sens_lbl.configure(text=f"{v:.1f}")
        if self._executor:
            self._executor.sensitivity = v

    def _save_settings_ui(self) -> None:
        port = self._get_validated_port()
        if port is None:
            return
        
        # Handle Windows startup registry
        want_startup = self._startup_var.get()
        if want_startup and not self._startup_enabled:
            if enable_startup():
                self._startup_enabled = True
                self.log.info("✓ App registered for Windows startup")
            else:
                self.log.warning("✗ Failed to register for Windows startup")
                self._startup_var.set(False)
        elif not want_startup and self._startup_enabled:
            if disable_startup():
                self._startup_enabled = False
                self.log.info("✓ App removed from Windows startup")
            else:
                self.log.warning("✗ Failed to remove from Windows startup")
                self._startup_var.set(True)
        
        data = {
            "port":        port,
            "sensitivity": round(self._sens_var.get(), 2),
            "auto_start":  self._autostart_var.get(),
        }
        self._settings = data
        _save_settings(data)
        self._port_lbl.configure(text=str(port))
        if self._executor:
            self._executor.sensitivity = data["sensitivity"]
        self.log.info("Settings saved — port=%d  sensitivity=%.1f  auto_start=%s",
                       data["port"], data["sensitivity"], data["auto_start"])

    def _get_validated_port(self, silent: bool = False) -> Optional[int]:
        try:
            port = int(self._port_var.get().strip())
            if not 1024 <= port <= 65535:
                raise ValueError
            return port
        except ValueError:
            if not silent:
                messagebox.showerror("Invalid Port",
                                      "Port must be an integer between 1024 and 65535.")
            return None

    def _gap(self, parent, h: int = 8) -> None:
        tk.Frame(parent, bg=M3["bg"], height=h).pack(fill=tk.X)

    # ── Close ─────────────────────────────────────────────────────────────────

    def _on_close(self) -> None:
        self._stop_server()
        self.destroy()
