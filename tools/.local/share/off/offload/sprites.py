from __future__ import annotations

import json
import os
import re
import subprocess
import time
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import TypeVar

CALL_TIMEOUT_S = 120
LONG_CALL_TIMEOUT_S = 900
RESTORE_TIMEOUT_S = 300
CONNECT_TIMEOUT_S = 20
DESTROY_RETRY_WAIT_S = 3
SPRITE_RETRY_WAITS_S = (2, 5, 10, 20)
# `sprite api` exits with curl's code: these never reached Fly (DNS, connect, TLS handshake)...
_UNSENT_CURL_CODES = frozenset({6, 7, 35})
# ...nor did a 28 that timed out connecting rather than mid-response.
_CONNECT_TIMEOUT = re.compile(r"Failed to connect|Connection timed out|Resolving timed out")
# These lost the connection before a full response: timeout, HTTP/2 framing, partial body, empty reply,
# send, receive, HTTP/2 stream reset.
_DROPPED_CURL_CODES = frozenset({16, 18, 28, 52, 55, 56, 92})
_HTTP_ERROR = re.compile(r"returned error: (\d{3})")


class SpriteError(Exception):
    pass


class SpriteCallError(SpriteError):
    def __init__(self, message: str, *, transient: bool, unsent: bool, status: int | None = None) -> None:
        super().__init__(message)
        self.transient = transient
        self.unsent = unsent
        self.status = status


@dataclass(frozen=True)
class SpriteInfo:
    name: str
    status: str
    url_auth: str


@dataclass(frozen=True)
class Checkpoint:
    id: str
    comment: str


def resolve_org() -> str:
    org = os.environ.get("OFF_ORG", "").strip()
    if not org:
        try:
            org = (Path.home() / ".config" / "off" / "org").read_text(encoding="utf-8").strip()
        except FileNotFoundError:
            org = ""
    if not org:
        raise SpriteError("no Sprites org configured; run just sprites-setup")
    return org


def summarize_output(text: str, lines: int = 4) -> str:
    kept = [line.strip() for line in text.splitlines() if line.strip()]
    return " | ".join(kept[-lines:])


class Sprites:
    def __init__(self, *, binary: str | None = None, org: str | None = None) -> None:
        self._binary = binary or os.environ.get("OFF_SPRITE_BIN") or "sprite"
        self._org = org or resolve_org()

    def list_sprites(self, prefix: str) -> list[SpriteInfo]:
        payload = _retry(
            lambda: _json_object(self._call(["list", "-o", self._org, "--json", "--prefix", prefix], CALL_TIMEOUT_S))
        )
        sprites = payload.get("sprites")
        if not isinstance(sprites, list):
            raise SpriteError("unexpected sprite list output: no sprites array")
        return [_sprite_info(item) for item in sprites]

    def create(self, name: str) -> None:
        self._call(["create", "-o", self._org, "--skip-console", name], CALL_TIMEOUT_S)

    def destroy(self, name: str) -> None:
        for attempt in (1, 2):
            self._call(["destroy", "-o", self._org, "--force", name], CALL_TIMEOUT_S)
            if not any(info.name == name for info in self.list_sprites(name)):
                return
            if attempt == 1:
                time.sleep(DESTROY_RETRY_WAIT_S)
        raise SpriteError(f"sprite {name} still exists after two destroy attempts")

    def api(
        self,
        name: str,
        path: str,
        method: str = "GET",
        body: object | None = None,
        *,
        timeout: float = CALL_TIMEOUT_S,
    ) -> str:
        return self._call(["api", "-o", self._org, "-s", name, path, "--", *_curl_args(method, body)], timeout)

    def org_api(self, path: str) -> str:
        return self._call(["api", "-o", self._org, path, "--", "-sSf"], CALL_TIMEOUT_S)

    def checkpoints(self, name: str) -> list[Checkpoint]:
        checkpoints: list[Checkpoint] = []
        for item in _retry(lambda: _json_list(self.api(name, "/checkpoints"))):
            record = _as_object(item, "checkpoint object")
            checkpoint_id = _text(record, "id")
            if checkpoint_id != "Current":
                checkpoints.append(Checkpoint(id=checkpoint_id, comment=_optional_text(record, "comment")))
        return checkpoints

    def checkpoint(self, name: str, comment: str, *, existing: Collection[str] = ()) -> Checkpoint:
        """Create a checkpoint; `existing` lists ids taken before, so a same-comment older one is never mistaken for it."""
        body = {"comment": comment}
        posted = _retry(
            lambda: self.api(name, "/checkpoint", "POST", body, timeout=LONG_CALL_TIMEOUT_S), unsent_only=True
        )
        events = _events(posted)
        _require_complete(events, "checkpoint")
        created = next(
            (cp for cp in self.checkpoints(name) if cp.comment == comment and cp.id not in existing), None
        )
        if created is None:
            raise SpriteError(f"checkpoint {comment!r} missing from {name} after create")
        return created

    def restore(self, name: str, checkpoint_id: str) -> None:
        """Restore, giving up once RESTORE_TIMEOUT_S has passed in total, retries included."""
        path = f"/checkpoints/{checkpoint_id}/restore"
        deadline = time.monotonic() + RESTORE_TIMEOUT_S

        def post() -> list[dict[str, object]]:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise SpriteError(f"restoring {checkpoint_id} on {name} took over {RESTORE_TIMEOUT_S}s")
            return _events(self.api(name, path, "POST", timeout=remaining))

        _require_complete(_retry(post), "restore")

    def delete_checkpoint(self, name: str, checkpoint_id: str) -> None:
        """A 404 means it's already gone, as after a retried DELETE whose first answer was lost."""
        try:
            _retry(lambda: self.api(name, f"/checkpoints/{checkpoint_id}", "DELETE"))
        except SpriteCallError as error:
            if error.status != 404:
                raise

    def set_network(self, name: str, rules: list[dict[str, str]]) -> None:
        _retry(lambda: self.api(name, "/policy/network", "POST", {"rules": rules}))

    def set_privileges(self, name: str, policy: Mapping[str, object]) -> None:
        _retry(lambda: self.api(name, "/policy/privileges", "POST", policy))

    def set_memory(self, name: str, policy: Mapping[str, object]) -> None:
        _retry(lambda: self.api(name, "/policy/resources", "POST", policy))

    def ensure_private_url(self, name: str, info: SpriteInfo) -> None:
        if info.url_auth != "sprite":
            self._call(["config", "update", "-o", self._org, "-s", name, "--url-auth", "sprite"], CALL_TIMEOUT_S)

    def exec_argv(
        self, name: str, command: list[str], *, cwd: str, uploads: Sequence[tuple[Path, str]]
    ) -> list[str]:
        argv = [self._binary, "exec", "-o", self._org, "-s", name, "--no-stdin", "--no-port-forward", "--dir", cwd]
        for source, dest in uploads:
            argv += ["--file", f"{source}:{dest}"]
        return [*argv, "--", *command]

    def start_exec(
        self, name: str, command: list[str], *, cwd: str, uploads: Sequence[tuple[Path, str]]
    ) -> subprocess.Popen[str]:
        try:
            return subprocess.Popen(
                self.exec_argv(name, command, cwd=cwd, uploads=uploads),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                errors="replace",
                bufsize=1,
            )
        except FileNotFoundError as error:
            raise SpriteError(f"sprite binary not found: {self._binary}") from error

    def rsync_shell(self, name: str) -> str:
        return f"{self._binary} exec -o {self._org} -s {name} --stdin --"

    def _call(self, args: list[str], timeout: float) -> str:
        argv = [self._binary, *args]
        try:
            completed = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
        except FileNotFoundError as error:
            raise SpriteError(f"sprite binary not found: {self._binary}") from error
        except subprocess.TimeoutExpired as error:
            raise SpriteError(f"sprite {args[0]} timed out after {timeout:g}s") from error
        if completed.returncode != 0:
            detail = summarize_output(completed.stderr) or summarize_output(completed.stdout)
            raise _call_error(args[0], completed.returncode, completed.stderr, detail)
        return completed.stdout


def _call_error(command: str, code: int, stderr: str, detail: str) -> SpriteCallError:
    message = f"sprite {command} exited {code}: {detail}"
    if command != "api":
        return SpriteCallError(message, transient=True, unsent=False)
    match = _HTTP_ERROR.search(stderr)
    status = int(match.group(1)) if match else None
    unsent = code in _UNSENT_CURL_CODES or (code == 28 and _CONNECT_TIMEOUT.search(stderr) is not None)
    busy = status is not None and (status == 429 or status >= 500)
    transient = unsent or busy or code in _DROPPED_CURL_CODES
    return SpriteCallError(message, transient=transient, unsent=unsent, status=status)


T = TypeVar("T")


def _retry(call: Callable[[], T], *, unsent_only: bool = False) -> T:
    """Retry 5xx answers and network failures; with `unsent_only`, only requests that never reached Fly."""
    for wait in SPRITE_RETRY_WAITS_S:
        try:
            return call()
        except SpriteCallError as error:
            if not (error.unsent if unsent_only else error.transient):
                raise
            time.sleep(wait)
    return call()


def _curl_args(method: str, body: object | None) -> list[str]:
    args = ["-sSf", "--connect-timeout", str(CONNECT_TIMEOUT_S), "-X", method]
    if body is not None:
        args += ["-H", "Content-Type: application/json", "-d", json.dumps(body)]
    return args


def _load(text: str) -> object:
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise SpriteError(f"unexpected sprite output: {error}") from error


def _json_object(text: str) -> dict[str, object]:
    return _as_object(_load(text), "JSON object")


def _json_list(text: str) -> list[object]:
    value = _load(text)
    if not isinstance(value, list):
        raise SpriteError("unexpected sprite output: expected a JSON list")
    return value


def _events(text: str) -> list[dict[str, object]]:
    return [_as_object(_load(line), "NDJSON event") for line in text.splitlines() if line.strip()]


def _require_complete(events: list[dict[str, object]], what: str) -> None:
    for event in events:
        if event.get("type") == "error":
            raise SpriteError(f"{what} failed: {json.dumps(event)}")
    if not any(event.get("type") == "complete" for event in events):
        raise SpriteError(f"{what} ended without a complete event")


def _as_object(value: object, what: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise SpriteError(f"unexpected sprite output: expected {what}")
    return value


def _text(record: Mapping[str, object], key: str) -> str:
    value = record.get(key)
    if not isinstance(value, str):
        raise SpriteError(f"unexpected sprite output: {key} is not a string")
    return value


def _optional_text(record: Mapping[str, object], key: str) -> str:
    value = record.get(key, "")
    if not isinstance(value, str):
        raise SpriteError(f"unexpected sprite output: {key} is not a string")
    return value


def _sprite_info(item: object) -> SpriteInfo:
    record = _as_object(item, "sprite object")
    settings = _as_object(record.get("url_settings"), "url_settings object")
    return SpriteInfo(name=_text(record, "name"), status=_text(record, "status"), url_auth=_text(settings, "auth"))
