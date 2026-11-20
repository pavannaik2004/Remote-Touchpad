"""Typed, forgiving access to ``settings.json``.

A bad or hand-edited file must never stop the app from starting: each field
is validated on its own and falls back to its default, and out-of-range
numbers are clamped. Saving merges into the existing JSON so keys written by
other versions survive.
"""

from __future__ import annotations

import json
import os
from dataclasses import asdict, dataclass

import config

PORT_MIN, PORT_MAX = 1024, 65535
SENS_MIN, SENS_MAX = 0.2, 3.0


@dataclass(frozen=True)
class Settings:
    port: int = config.PORT
    sensitivity: float = 1.0
    auto_start: bool = False
    close_to_tray: bool = True


def _read(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def load_settings(path: str) -> Settings:
    raw = _read(path)
    d = Settings()

    port = raw.get("port")
    if not (isinstance(port, int) and not isinstance(port, bool)
            and PORT_MIN <= port <= PORT_MAX):
        port = d.port

    sens = raw.get("sensitivity")
    if isinstance(sens, (int, float)) and not isinstance(sens, bool):
        sens = round(min(max(float(sens), SENS_MIN), SENS_MAX), 2)
    else:
        sens = d.sensitivity

    def flag(key: str, default: bool) -> bool:
        v = raw.get(key)
        return v if isinstance(v, bool) else default

    return Settings(
        port=port,
        sensitivity=sens,
        auto_start=flag("auto_start", d.auto_start),
        close_to_tray=flag("close_to_tray", d.close_to_tray),
    )


def save_settings(settings: Settings, path: str) -> None:
    data = _read(path)
    data.update(asdict(settings))
    tmp = path + ".tmp"
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, path)
