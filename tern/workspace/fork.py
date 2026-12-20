#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import subprocess
import sys

TIMEOUT = 30
OMP = "omp"
PROC = "/proc"
SESSION_SUFFIX = ".jsonl"
GONE = (FileNotFoundError, ProcessLookupError, PermissionError)


class ForkError(Exception):
    pass


def child_env() -> dict:
    return {
        name: value
        for name, value in os.environ.items()
        if name != "TERN_PANE_SOCKET" and not name.startswith("TERN_WINDOW_")
    }


def run_tern(args: list[str], env: dict) -> str:
    command = ["tern", *args]
    shown = " ".join(command)
    try:
        result = subprocess.run(command, capture_output=True, text=True, check=False, env=env, timeout=TIMEOUT)
    except subprocess.TimeoutExpired as error:
        raise ForkError(f"`{shown}` timed out after {TIMEOUT}s") from error
    except OSError as error:
        raise ForkError(f"could not run `{shown}`: {error}") from error
    if result.returncode != 0:
        detail = result.stderr.strip()
        suffix = f": {detail}" if detail else ""
        raise ForkError(f"`{shown}` exited {result.returncode}{suffix}")
    return result.stdout


def tern_json(verb: str, env: dict) -> dict:
    output = run_tern([verb, "--json"], env)
    shown = f"tern {verb} --json"
    try:
        decoded = json.loads(output)
    except json.JSONDecodeError as error:
        raise ForkError(f"`{shown}` printed invalid JSON: {error}") from error
    if not isinstance(decoded, dict):
        raise ForkError(f"`{shown}` printed a JSON value that is not an object")
    return decoded


def own_pane() -> int:
    value = os.environ.get("TERN_PANE")
    if value is None:
        raise ForkError("TERN_PANE is not set; run tern-omp-fork inside a Tern pane")
    try:
        return int(value)
    except ValueError as error:
        raise ForkError(f"TERN_PANE is not a pane id: {value!r}") from error


def split_origin(layout: dict, pane: int) -> int | None:
    if "Split" not in layout:
        return None
    split = layout["Split"]
    if split["axis"] == "Row" and split["b"] == {"Leaf": pane} and "Leaf" in split["a"]:
        return split["a"]["Leaf"]
    for child in (split["a"], split["b"]):
        origin = split_origin(child, pane)
        if origin is not None:
            return origin
    return None


def origin_pane(listing: dict, pane: int) -> int:
    for session in listing["sessions"]:
        for tab in session["tabs"]:
            origin = split_origin(tab["splits"], pane)
            if origin is not None:
                return origin
    raise ForkError(f"pane {pane} is not the right half of a split; run tern-omp-fork from a forked pane")


def origin_session(inspection: dict, origin: int) -> tuple[str, str | None]:
    entries = [entry for entry in inspection["panes"] if entry["pane"] == origin]
    if not entries:
        raise ForkError(f"origin pane {origin} is missing from the daemon's pane list")
    session_file = entries[0].get("omp_session_file")
    if not isinstance(session_file, str) or not session_file:
        raise ForkError(f"origin pane {origin} has no omp_session_file (not an omp session)")
    cwd = entries[0].get("cwd")
    if not isinstance(cwd, str) or not cwd:
        return session_file, None
    return session_file, cwd


def reported_session() -> tuple[str, str | None]:
    pane = own_pane()
    env = child_env()
    origin = origin_pane(tern_json("ls", env), pane)
    return origin_session(tern_json("inspect", env), origin)


def origin_argument(argv: list[str]) -> int | None:
    if not argv:
        return None
    if len(argv) > 1:
        raise ForkError("usage: tern-omp-fork [PANE]")
    try:
        return int(argv[0])
    except ValueError as error:
        raise ForkError(f"not a pane id: {argv[0]!r}") from error


def read_bytes(path: str) -> bytes | None:
    try:
        with open(path, "rb") as handle:
            return handle.read()
    except GONE:
        return None


def link_target(path: str) -> str | None:
    try:
        return os.readlink(path)
    except GONE:
        return None


def open_session_files(process: str) -> list[str]:
    directory = os.path.join(process, "fd")
    try:
        names = os.listdir(directory)
    except GONE:
        return []
    targets = {link_target(os.path.join(directory, name)) for name in names}
    files = sorted(target for target in targets if target is not None and target.endswith(SESSION_SUFFIX))
    return [
        file
        for file in files
        if not any(file.startswith(other[: -len(SESSION_SUFFIX)] + "/") for other in files)
    ]


def pane_session(pane: int) -> tuple[str, str]:
    marker = f"TERN_PANE={pane}".encode()
    in_pane = False
    chats = []
    for name in os.listdir(PROC):
        if not name.isdigit():
            continue
        process = os.path.join(PROC, name)
        environ = read_bytes(os.path.join(process, "environ"))
        if environ is None or marker not in environ.split(b"\0"):
            continue
        in_pane = True
        command = read_bytes(os.path.join(process, "cmdline"))
        stdin = link_target(os.path.join(process, "fd", "0"))
        cwd = link_target(os.path.join(process, "cwd"))
        if command is None or stdin is None or cwd is None:
            continue
        if not stdin.startswith("/dev/pts/"):
            continue
        if not any(os.path.basename(word) == b"omp" for word in command.split(b"\0")[:2]):
            continue
        chats.append((cwd, open_session_files(process)))
    if not in_pane:
        raise ForkError(
            f"no process here carries TERN_PANE={pane}; open the chat in a terminal started after its shell began passing TERN_PANE"
        )
    if len(chats) != 1:
        raise ForkError(f"pane {pane} runs {len(chats)} interactive omp chats, expected one")
    cwd, files = chats[0]
    if len(files) != 1:
        raise ForkError(f"omp in pane {pane} has {len(files)} session files open, expected one")
    return files[0], cwd


def main(argv: list[str]) -> int:
    try:
        origin = origin_argument(argv)
        if origin is None:
            session_file, cwd = reported_session()
        else:
            session_file, cwd = pane_session(origin)
        if not os.path.isfile(session_file):
            raise ForkError(f"omp session file does not exist: {session_file}")
        if cwd is not None:
            os.chdir(cwd)
        if origin is None:
            run_tern(["move", str(own_pane()), "new-tab"], child_env())
        os.execvp(OMP, [OMP, "--fork", session_file])
    except (ForkError, OSError) as error:
        print(f"tern-omp-fork: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
