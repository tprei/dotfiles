from __future__ import annotations

import os

SESSION_SUFFIX = ".jsonl"
GONE = (FileNotFoundError, ProcessLookupError, PermissionError)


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


def pane_processes(proc: str, pane: int) -> list[str]:
    marker = f"TERN_PANE={pane}".encode()
    found = []
    for name in os.listdir(proc):
        if not name.isdigit():
            continue
        process = os.path.join(proc, name)
        environ = read_bytes(os.path.join(process, "environ"))
        if environ is not None and marker in environ.split(b"\0"):
            found.append(process)
    return found


def is_interactive_omp(process: str) -> bool:
    command = read_bytes(os.path.join(process, "cmdline"))
    stdin = link_target(os.path.join(process, "fd", "0"))
    if command is None or stdin is None or not stdin.startswith("/dev/pts/"):
        return False
    return any(os.path.basename(word) == b"omp" for word in command.split(b"\0")[:2])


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
