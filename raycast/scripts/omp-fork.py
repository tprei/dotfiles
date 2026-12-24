#!/usr/bin/python3

# @raycast.schemaVersion 1
# @raycast.title Fork focused omp session
# @raycast.mode silent
# @raycast.packageName omp
# @raycast.description Forks the omp session running in Tern's shown focused pane into a new tab.

from __future__ import annotations

import json
import os
import pwd
import subprocess
import sys
from typing import NamedTuple

TERN = "/Applications/Tern.app/Contents/MacOS/tern"
SELECTION_VARS = ("TERN_PANE", "TERN_PANE_SOCKET", "TERN_WINDOW_KEY", "TERN_WINDOW_SOCKET")
SUBPROCESS_TIMEOUT = 30.0
FORK = 'exec omp --fork "$1"'


class Chat(NamedTuple):
    pane: int
    session_file: str
    cwd: str | None


class ForkError(Exception):
    pass


def _window_keys(snapshot: dict) -> set:
    clients = snapshot.get("clients") or []
    return {client.get("window") for client in clients if client.get("kind") == "window"}


def focused_chat(snapshot: dict) -> Chat:
    windows = _window_keys(snapshot)
    if len(windows) != 1:
        raise ForkError(f"expected exactly one Tern window, found {len(windows)}")

    focused = []
    for session in snapshot.get("sessions") or []:
        if session.get("shown") is not True:
            continue
        for tab in session.get("tabs") or []:
            if tab.get("shown") is not True:
                continue
            for block in tab.get("blocks") or []:
                if block.get("focused") is True:
                    focused.append(block)
    if len(focused) != 1:
        raise ForkError(
            f"expected exactly one focused block in the shown tab of a shown session, found {len(focused)}"
        )
    pane_id = focused[0].get("id")
    if not isinstance(pane_id, int):
        raise ForkError(f"focused block has no pane id: {focused[0]!r}")

    panes = snapshot.get("panes") or []
    entries = [pane for pane in panes if pane.get("pane") == pane_id]
    if not entries:
        raise ForkError(f"focused pane {pane_id} is missing from the daemon's pane list")
    session_file = entries[0].get("omp_session_file")
    if not isinstance(session_file, str) or not session_file:
        raise ForkError(f"focused pane {pane_id} has no omp_session_file (not an omp session)")
    cwd = entries[0].get("cwd")
    return Chat(pane_id, session_file, cwd if isinstance(cwd, str) and cwd else None)


def _tern(args: list[str]) -> dict:
    shown = f"tern {' '.join(args[:3])}"
    env = {name: value for name, value in os.environ.items() if name not in SELECTION_VARS}
    try:
        result = subprocess.run(
            [TERN, *args], capture_output=True, text=True, timeout=SUBPROCESS_TIMEOUT, env=env, check=False
        )
    except subprocess.TimeoutExpired as error:
        raise ForkError(f"`{shown}` timed out after {SUBPROCESS_TIMEOUT:g}s") from error
    except OSError as error:
        raise ForkError(f"could not run {TERN}: {error}") from error
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or "no output"
        raise ForkError(f"`{shown}` failed ({result.returncode}): {detail}")
    try:
        answer = json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ForkError(f"`{shown}` printed invalid JSON: {error}") from error
    if not isinstance(answer, dict):
        raise ForkError(f"`{shown}` printed a JSON value that is not an object")
    return answer


def fork_focused() -> int:
    chat = focused_chat(_tern(["inspect", "--json"]))
    shell = pwd.getpwuid(os.getuid()).pw_shell
    folder = ["--cwd", chat.cwd] if chat.cwd else []
    opened = _tern(["new", "tab", "--json", *folder, "--", shell, "-lic", FORK, shell, chat.session_file])
    block = opened.get("block")
    if not isinstance(block, int):
        raise ForkError(f"`tern new tab` returned no block id: {opened!r}")
    _tern(["focus", str(block), "--json"])
    return chat.pane


def main() -> int:
    try:
        pane = fork_focused()
    except ForkError as error:
        print(f"omp-fork: {error}")
        return 1
    print(f"Forked the omp session in pane {pane} into a new tab.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
