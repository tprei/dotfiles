#!/usr/bin/env python3

from __future__ import annotations

import os
import sys

OMP = "omp"
PROC = "/proc"


class ForkError(Exception):
    pass


def pane_argument(argv: list[str]) -> int:
    if len(argv) != 1:
        raise ForkError("usage: tern-omp-fork PANE")
    try:
        return int(argv[0])
    except ValueError as error:
        raise ForkError(f"not a pane id: {argv[0]!r}") from error


def pane_session(pane: int) -> tuple[str, str]:
    sys.dont_write_bytecode = True
    sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
    import pane as panes

    processes = panes.pane_processes(PROC, pane)
    if not processes:
        raise ForkError(
            f"no process here carries TERN_PANE={pane}; open the chat in a terminal started after its shell began passing TERN_PANE"
        )
    chats = [
        (cwd, panes.open_session_files(process))
        for process in processes
        if panes.is_interactive_omp(process) and (cwd := panes.link_target(os.path.join(process, "cwd"))) is not None
    ]
    if len(chats) != 1:
        raise ForkError(f"pane {pane} runs {len(chats)} interactive omp chats, expected one")
    cwd, files = chats[0]
    if len(files) != 1:
        raise ForkError(f"omp in pane {pane} has {len(files)} session files open, expected one")
    return files[0], cwd


def main(argv: list[str]) -> int:
    try:
        session_file, cwd = pane_session(pane_argument(argv))
        if not os.path.isfile(session_file):
            raise ForkError(f"omp session file does not exist: {session_file}")
        os.chdir(cwd)
        os.execvp(OMP, [OMP, "--fork", session_file])
    except (ForkError, OSError) as error:
        print(f"tern-omp-fork: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
