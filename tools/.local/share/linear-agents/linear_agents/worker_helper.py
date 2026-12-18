from __future__ import annotations

import base64
import binascii
import json
import logging
import subprocess
import sys
import threading
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from typing import IO

HELPER_TIMEOUT_S = 900
RESTORE_MISSING = 3


class HelperError(Exception):
    def __init__(self, message: str, status: int) -> None:
        super().__init__(message)
        self.status = status


@dataclass(frozen=True)
class Prepared:
    root: str
    repos: Mapping[str, str]
    branches: Mapping[str, str]


@dataclass(frozen=True)
class Output:
    name: str
    mtime_ns: int
    data: bytes


@dataclass(frozen=True)
class WatchLine:
    ticket: str
    offset: int
    line: str | None


class Helper:
    def __init__(self, argv: Sequence[str]) -> None:
        self._argv = list(argv)

    def run(self, *args: str, stdin: str | None = None) -> str:
        try:
            done = subprocess.run(
                [*self._argv, *args],
                input=stdin,
                capture_output=True,
                text=True,
                check=False,
                timeout=HELPER_TIMEOUT_S,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise HelperError(f"{args[0]}: {error}", 1) from error
        if done.returncode != 0:
            raise HelperError(f"{args[0]} exited {done.returncode}: {done.stderr.strip()[-500:]}", done.returncode)
        return done.stdout

    def prepare(self, ticket: str, project: str, slug: str) -> Prepared:
        data = _object(json.loads(self.run("prepare", ticket, project, slug)))
        return Prepared(_text(data, "root"), _text_map(data, "repos"), _text_map(data, "branches"))

    def ls(self) -> str:
        return self.run("ls")

    def outputs(self, ticket: str, since_ns: int) -> list[Output]:
        return [_output(item) for item in _list(json.loads(self.run("outputs", ticket, str(since_ns))))]

    def watch(self, on_line: Callable[[WatchLine], None], on_exit: Callable[[], None]) -> Watcher:
        return Watcher([*self._argv, "watch"], on_line, on_exit)


class Watcher:
    def __init__(
        self,
        argv: Sequence[str],
        on_line: Callable[[WatchLine], None],
        on_exit: Callable[[], None],
    ) -> None:
        self._on_line = on_line
        self._on_exit = on_exit
        self._send_lock = threading.Lock()
        self._proc = subprocess.Popen(
            list(argv), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8", bufsize=1
        )
        threading.Thread(target=self._read, daemon=True).start()

    def watch(self, ticket: str, session_uuid: str, offset: int) -> None:
        self._send({"op": "watch", "ticket": ticket, "uuid": session_uuid, "offset": offset})

    def unwatch(self, ticket: str) -> None:
        self._send({"op": "unwatch", "ticket": ticket})

    def close(self) -> None:
        if self._proc.stdin is not None:
            self._proc.stdin.close()
        self._proc.wait()

    def _send(self, op: Mapping[str, object]) -> None:
        stdin = self._proc.stdin
        if stdin is None:
            raise HelperError("watch process has no stdin", 1)
        try:
            with self._send_lock:
                stdin.write(json.dumps(op) + "\n")
                stdin.flush()
        except (OSError, ValueError) as error:
            raise HelperError(f"watch process rejected a request: {error}", 1) from error

    def _read(self) -> None:
        stdout: IO[str] | None = self._proc.stdout
        if stdout is None:
            raise HelperError("watch process has no stdout", 1)
        try:
            for raw in stdout:
                self._deliver(raw)
        except (OSError, ValueError, HelperError) as error:
            print(f"watch stream failed, restarting: {error}", file=sys.stderr, flush=True)
            self._proc.kill()
        finally:
            self._proc.wait()
            self._on_exit()

    def _deliver(self, raw: str) -> None:
        line = _watch_line(raw)
        try:
            self._on_line(line)
        except Exception:
            logging.getLogger(__name__).exception("watch line failed; continuing with the next line")


def session_blocks(listing: str, session: str) -> frozenset[str]:
    try:
        data = _object(json.loads(listing))
    except ValueError as error:
        raise HelperError(f"tern ls output is not JSON: {error}", 1) from error
    blocks: set[str] = set()
    for item in _list(data.get("sessions")):
        entry = _object(item)
        if entry.get("name") != session:
            continue
        for tab in _list(entry.get("tabs")):
            for block in _list(_object(tab).get("blocks")):
                blocks.add(str(_int(_object(block), "id")))
    return frozenset(blocks)


def _watch_line(raw: str) -> WatchLine:
    data = _object(json.loads(raw))
    ticket = _text(data, "ticket")
    offset = _int(data, "offset")
    if "line" in data:
        return WatchLine(ticket, offset, _text(data, "line"))
    if "skipped" in data:
        return WatchLine(ticket, offset, None)
    raise HelperError("watch line has neither line nor skipped", 1)


def _output(value: object) -> Output:
    data = _object(value)
    try:
        payload = base64.b64decode(_text(data, "base64"), validate=True)
    except binascii.Error as error:
        raise HelperError(f"output payload is not base64: {error}", 1) from error
    return Output(_text(data, "name"), _int(data, "mtime_ns"), payload)


def _object(value: object) -> Mapping[str, object]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise HelperError("helper JSON is not an object", 1)
    return {str(key): item for key, item in value.items() if isinstance(key, str)}


def _list(value: object) -> list[object]:
    if not isinstance(value, list):
        raise HelperError("helper JSON is not a list", 1)
    return list(value)


def _text(data: Mapping[str, object], key: str) -> str:
    value = data.get(key)
    if not isinstance(value, str):
        raise HelperError(f"helper field {key} is not text", 1)
    return value


def _int(data: Mapping[str, object], key: str) -> int:
    value = data.get(key)
    if not isinstance(value, int) or isinstance(value, bool):
        raise HelperError(f"helper field {key} is not an integer", 1)
    return value


def _text_map(data: Mapping[str, object], key: str) -> dict[str, str]:
    value = data.get(key)
    if not isinstance(value, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in value.items()):
        raise HelperError(f"helper field {key} is not a text map", 1)
    return {str(k): str(v) for k, v in value.items() if isinstance(k, str) and isinstance(v, str)}
