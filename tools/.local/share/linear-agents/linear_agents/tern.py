from __future__ import annotations

import json
import os
import subprocess
import time
from typing import Final

TERN_TIMEOUT_S: Final = 30
TERN: Final = "/usr/local/lib/linear-agents/bin/tern"
DAEMON_WAIT_S: Final = 15.0
DAEMON_POLL_S: Final = 0.1


class TernError(Exception):
    pass


def _await_daemon() -> None:
    socket = os.environ.get("TERN_DAEMON_SOCKET")
    if not socket:
        return
    deadline = time.monotonic() + DAEMON_WAIT_S
    while not os.path.exists(socket):
        if time.monotonic() >= deadline:
            raise TernError(f"tern daemon socket {socket} did not appear")
        time.sleep(DAEMON_POLL_S)


def _tern(args: list[str]) -> str:
    _await_daemon()
    try:
        completed = subprocess.run(
            [TERN, *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=TERN_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise TernError(f"tern {args[0]}: {error}") from error
    if completed.returncode != 0:
        raise TernError(f"tern {args[0]} failed: {completed.stderr.strip()}")
    return completed.stdout


def new_session(name: str, cwd: str, argv: list[str]) -> str:
    block = _tern(["new", "session", name, "--cwd", cwd, "--", *argv]).strip()
    if not block:
        raise TernError("tern new session printed no block id")
    return block


def send_paste(block: str, text: str) -> None:
    _tern(["send", block, "paste", "--", text])


def send_keys(block: str, key: str) -> None:
    _tern(["send", block, "keys", key])


def ls() -> dict[str, object]:
    output = _tern(["ls", "--json"])
    try:
        decoded = json.loads(output)
    except json.JSONDecodeError as error:
        raise TernError(f"tern ls --json printed invalid JSON: {error}") from error
    if not isinstance(decoded, dict):
        raise TernError("tern ls --json printed a non-object")
    return decoded


def kill_session(name: str) -> None:
    _tern(["kill", "session", name])


def session_blocks(name: str) -> list[str]:
    blocks: list[str] = []
    for session in _list(_field(ls(), "sessions")):
        if _field(session, "name") != name:
            continue
        for tab in _list(_field(session, "tabs")):
            for block in _list(_field(tab, "blocks")):
                blocks.append(_block_id(_field(block, "id")))
    return blocks


def _block_id(value: object) -> str:
    if not isinstance(value, int) or isinstance(value, bool):
        raise TernError("tern ls --json: block id must be an integer")
    return str(value)


def session_exists(name: str) -> bool:
    return any(_field(session, "name") == name for session in _list(_field(ls(), "sessions")))


def _field(value: object, key: str) -> object:
    if not isinstance(value, dict):
        raise TernError(f"tern ls --json: expected an object with {key}")
    fields: dict[str, object] = value
    return fields.get(key)


def _list(value: object) -> list[object]:
    if not isinstance(value, list):
        raise TernError("tern ls --json: expected a list")
    items: list[object] = value
    return items
