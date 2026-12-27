from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

CALL_TIMEOUT_S = 30


def on_wsl() -> bool:
    return "WSL_DISTRO_NAME" in os.environ


def _output(argv: list[str]) -> str:
    result = subprocess.run(
        argv,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        timeout=CALL_TIMEOUT_S,
        check=True,
    )
    return result.stdout.strip()


def plugin_data(plugin: str) -> Path:
    override = os.environ.get("TERN_CONFIG_DIR")
    if override:
        state = Path(override)
    elif on_wsl():
        state = Path(_output(["wslpath", _output(["cmd.exe", "/d", "/c", "echo %LOCALAPPDATA%"])])) / "Tern"
    elif sys.platform == "darwin":
        state = Path.home() / "Library/Application Support/Tern"
    else:
        state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "tern"
    return state / "plugin-data" / plugin
