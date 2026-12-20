from __future__ import annotations

import json
import os
import subprocess
import sys

TIMEOUT = 30
OMP = "omp"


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


def main() -> int:
    try:
        pane = own_pane()
        env = child_env()
        origin = origin_pane(tern_json("ls", env), pane)
        session_file, cwd = origin_session(tern_json("inspect", env), origin)
        if not os.path.isfile(session_file):
            raise ForkError(f"omp session file does not exist: {session_file}")
        if cwd is not None:
            os.chdir(cwd)
        run_tern(["move", str(pane), "new-tab"], env)
        os.execvp(OMP, [OMP, "--fork", session_file])
    except (ForkError, OSError) as error:
        print(f"tern-omp-fork: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
