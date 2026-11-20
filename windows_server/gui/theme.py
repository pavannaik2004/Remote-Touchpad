"""Palette + stylesheet. Follows the Windows light/dark setting.

The look is quiet on purpose: neutral purple-tinted surfaces, one accent,
sentence-case text. The pairing PIN on the Home page is the one loud
element (see ``#pinLabel``).
"""

from __future__ import annotations

from PySide6.QtCore import Qt
from PySide6.QtGui import QColor, QGuiApplication, QPalette
from PySide6.QtWidgets import QApplication

DARK = {
    "bg": "#17151C",
    "sidebar": "#1C1922",
    "surface": "#211E28",
    "raised": "#2B2733",
    "border": "#38333F",
    "text": "#ECE6F0",
    "muted": "#A59DB0",
    "accent": "#D0BCFF",
    "on_accent": "#381E72",
    "accent_soft": "#3B3150",
    "ok": "#7FD8A6",
    "warn": "#F4C77B",
    "err": "#F2B8B5",
}

LIGHT = {
    "bg": "#F7F5FA",
    "sidebar": "#EFEBF5",
    "surface": "#FFFFFF",
    "raised": "#F3EFF8",
    "border": "#DED8E6",
    "text": "#1D1A22",
    "muted": "#625B6E",
    "accent": "#6750A4",
    "on_accent": "#FFFFFF",
    "accent_soft": "#E9DDFF",
    "ok": "#1E7A4A",
    "warn": "#8A5A00",
    "err": "#B3261E",
}

FONT = '"Segoe UI Variable Text", "Segoe UI", sans-serif'
FONT_DISPLAY = '"Segoe UI Variable Display", "Segoe UI", sans-serif'

_current: dict[str, str] = DARK


def colors() -> dict[str, str]:
    """The palette currently applied."""
    return _current


def _scheme() -> str:
    hints = QGuiApplication.styleHints()
    return "light" if hints.colorScheme() == Qt.ColorScheme.Light else "dark"


def _stylesheet(c: dict[str, str]) -> str:
    return f"""
    * {{ font-family: {FONT}; font-size: 10pt; color: {c['text']}; }}
    QMainWindow, #pages, #pages > QWidget {{ background: {c['bg']}; }}
    QToolTip {{ background: {c['raised']}; border: 1px solid {c['border']}; padding: 4px; }}

    #sidebarColumn {{ background: {c['sidebar']}; border-right: 1px solid {c['border']}; }}
    #sidebar {{ background: transparent; border: none; padding: 8px 8px; outline: 0; }}
    #sidebar::item {{ padding: 9px 14px; margin: 2px 0; border-radius: 8px; color: {c['muted']}; }}
    #sidebar::item:hover {{ background: {c['raised']}; color: {c['text']}; }}
    #sidebar::item:selected {{ background: {c['accent_soft']}; color: {c['text']}; font-weight: 600; }}
    #appTitle {{ font-family: {FONT_DISPLAY}; font-size: 11pt; font-weight: 600; padding: 18px 22px 6px 22px; }}

    #pageTitle {{ font-family: {FONT_DISPLAY}; font-size: 17pt; font-weight: 600; }}
    #muted, QLabel[role="muted"] {{ color: {c['muted']}; }}

    #card {{ background: {c['surface']}; border: 1px solid {c['border']}; border-radius: 14px; }}
    #card[dimmed="true"] QLabel {{ color: {c['muted']}; }}

    #pinLabel {{
        font-family: {FONT_DISPLAY}; font-size: 30pt; font-weight: 600;
        letter-spacing: 4px; color: {c['accent']};
    }}
    #addressLabel {{ font-family: {FONT_DISPLAY}; font-size: 14pt; font-weight: 500; }}
    #qrFrame {{ background: #FFFFFF; border-radius: 10px; }}
    #qrPlaceholder {{ background: {c['raised']}; border-radius: 10px; color: {c['muted']}; }}

    QFrame[role="deviceRow"] {{
        background: {c['surface']}; border: 1px solid {c['border']}; border-radius: 12px;
    }}
    QFrame[role="deviceRow"] QLabel {{ background: transparent; border: none; }}
    #deviceName {{ font-weight: 600; }}
    #pairedLabel {{ font-size: 9pt; }}
    #deviceDot {{ font-size: 11pt; color: {c['border']}; }}
    #deviceDot[connected="true"] {{ color: {c['ok']}; }}

    #statusPill {{ border-radius: 11px; padding: 3px 12px; font-weight: 600; font-size: 9pt; }}
    #statusPill[state="stopped"] {{ background: {c['raised']}; color: {c['muted']}; }}
    #statusPill[state="starting"] {{ background: {c['raised']}; color: {c['warn']}; }}
    #statusPill[state="running"] {{ background: {c['raised']}; color: {c['ok']}; }}
    #statusPill[state="error"] {{ background: {c['raised']}; color: {c['err']}; }}

    QPushButton {{
        background: {c['raised']}; border: 1px solid {c['border']}; border-radius: 8px;
        padding: 7px 16px;
    }}
    QPushButton:hover {{ border-color: {c['muted']}; }}
    QPushButton:focus {{ border-color: {c['accent']}; }}
    QPushButton:disabled {{ color: {c['muted']}; }}
    QPushButton[kind="primary"] {{
        background: {c['accent']}; color: {c['on_accent']}; border: none; font-weight: 600;
        padding: 8px 20px;
    }}
    QPushButton[kind="primary"]:disabled {{ background: {c['raised']}; color: {c['muted']}; }}
    QPushButton[kind="danger"] {{ color: {c['err']}; }}
    QPushButton[kind="link"] {{ background: transparent; border: none; color: {c['accent']}; padding: 4px 6px; }}
    QPushButton[kind="link"]:hover {{ text-decoration: underline; }}

    QLineEdit, QSpinBox, QComboBox, QPlainTextEdit {{
        background: {c['surface']}; border: 1px solid {c['border']}; border-radius: 8px;
        padding: 5px 8px; selection-background-color: {c['accent_soft']};
    }}
    /* Hide spin arrows here, not with setButtonSymbols(NoButtons): under a
       stylesheet that collapses the inner line edit to 1 px. Arrow keys still work. */
    QSpinBox::up-button, QSpinBox::down-button {{ width: 0px; border: none; }}
    QLineEdit:focus, QSpinBox:focus, QComboBox:focus {{ border-color: {c['accent']}; }}
    QPlainTextEdit#logView {{ font-family: "Cascadia Mono", Consolas, monospace; font-size: 9pt; }}
    QCheckBox {{ spacing: 10px; }}
    QSlider::groove:horizontal {{ height: 4px; background: {c['border']}; border-radius: 2px; }}
    QSlider::sub-page:horizontal {{ background: {c['accent']}; border-radius: 2px; }}
    QSlider::handle:horizontal {{
        background: {c['accent']}; width: 16px; height: 16px; margin: -6px 0; border-radius: 8px;
    }}
    QScrollArea {{ background: transparent; border: none; }}
    QScrollArea > QWidget > QWidget {{ background: transparent; }}
    a {{ color: {c['accent']}; }}
    """


def _palette(c: dict[str, str]) -> QPalette:
    p = QPalette()
    role = QPalette.ColorRole
    p.setColor(role.Window, QColor(c["bg"]))
    p.setColor(role.WindowText, QColor(c["text"]))
    p.setColor(role.Base, QColor(c["surface"]))
    p.setColor(role.AlternateBase, QColor(c["raised"]))
    p.setColor(role.Text, QColor(c["text"]))
    p.setColor(role.Button, QColor(c["raised"]))
    p.setColor(role.ButtonText, QColor(c["text"]))
    p.setColor(role.Highlight, QColor(c["accent"]))
    p.setColor(role.HighlightedText, QColor(c["on_accent"]))
    p.setColor(role.Link, QColor(c["accent"]))
    p.setColor(role.PlaceholderText, QColor(c["muted"]))
    p.setColor(role.ToolTipBase, QColor(c["raised"]))
    p.setColor(role.ToolTipText, QColor(c["text"]))
    return p


def apply_theme(app: QApplication) -> str:
    """Apply Fusion + palette + QSS for the current Windows scheme.

    Re-applies automatically when the user switches Windows light/dark.
    Returns ``"dark"`` or ``"light"``.
    """
    global _current
    scheme = _scheme()
    _current = LIGHT if scheme == "light" else DARK
    app.setStyle("Fusion")
    app.setPalette(_palette(_current))
    app.setStyleSheet(_stylesheet(_current))
    if not app.property("_themeHooked"):
        app.setProperty("_themeHooked", True)
        QGuiApplication.styleHints().colorSchemeChanged.connect(
            lambda _s: apply_theme(app)
        )
    return scheme


def repolish(widget, recursive: bool = False) -> None:
    """Re-evaluate property-based selectors (e.g. ``[state="running"]``).

    With *recursive*, descendants are re-polished too — needed when a
    selector keys on an ancestor's property (``#card[dimmed="true"] QLabel``),
    because Qt only re-styles the widget whose property changed.
    """
    targets = [widget]
    if recursive:
        from PySide6.QtWidgets import QWidget
        targets += widget.findChildren(QWidget)
    for w in targets:
        style = w.style()
        style.unpolish(w)
        style.polish(w)
        w.update()
