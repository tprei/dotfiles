from __future__ import annotations

import argparse
import base64
import contextlib
import errno
import fcntl
import json
import logging
import os
import queue
import re
import stat
import subprocess
import sys
import threading
import time
from collections import deque
from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO, Final, TextIO

from linear_agents import tern
from linear_agents.config import (
    SESSION_UUID,
    AgentsConfig,
    ConfigError,
    ProjectSpec,
    RepoSpec,
    load_config,
)

CONFIG_PATH = Path("/etc/linear-agents/projects.json")
SANDBOX: Final = "/opt/linear-agents/bin/agent-sandbox"
GIT: Final = "/usr/bin/git"
MKDIR: Final = "/usr/bin/mkdir"
RM: Final = "/usr/bin/rm"
RULES: Final = "/opt/linear-agents/ticket-rules.md"
PROMPT_DIR: Final = Path("/var/lib/linear-agents-in")
GIT_TIMEOUT_S: Final = 600
POLL_S: Final = 0.25
MAX_LINE_BYTES: Final = 1024 * 1024
SCAN_CHUNK_BYTES: Final = 64 * 1024
MAX_OUTPUT_BYTES: Final = 10 * 1024 * 1024
MAX_OUTPUT_FILES: Final = 10
MAX_OUTPUTS_BYTES: Final = 20 * 1024 * 1024
POLL_BUDGET_BYTES: Final = 4 * 1024 * 1024
BLOCK_LISTED_TIMEOUT_S: Final = 3
PASTE_SETTLE_S: Final = 1.0
SUBMIT_POLL_S: Final = 0.5
SUBMIT_CONFIRM_S: Final = 10.0
SUBMIT_ATTEMPTS: Final = 3
SKIPPED_OPEN_ERRORS: Final = frozenset({errno.ENOENT, errno.ENOTDIR, errno.ELOOP, errno.ENXIO, errno.EACCES})
DIRECTORY_FLAGS: Final = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
FILE_FLAGS: Final = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
SESSION_SEARCH_DEPTH: Final = 4
SESSION_SEARCH_ENTRIES: Final = 5000
SESSION_RETRY_S: Final = 5
LOG: Final = logging.getLogger(__name__)
MEMORY_MAX: Final = re.compile(r"[1-9][0-9]{0,5}[MG]")
NON_NEGATIVE: Final = re.compile(r"0|[1-9][0-9]*")
SLUG: Final = re.compile(r"[a-z0-9][a-z0-9-]{0,39}")
BLOCK: Final = re.compile(r"[A-Za-z0-9@][A-Za-z0-9_./@-]{0,127}")
COMMANDS: Final[tuple[tuple[str, tuple[str, ...]], ...]] = (
    ("prepare", ("ticket", "project", "slug")),
    ("start", ("ticket", "project", "uuid", "memory_max")),
    ("restore", ("ticket", "project", "uuid", "memory_max")),
    ("send", ("ticket", "block", "uuid")),
    ("stop", ("ticket", "block")),
    ("outputs", ("ticket", "since_epoch")),
    ("ls", ()),
    ("watch", ()),
    ("cleanup", ("ticket", "project")),
)


class HelperError(Exception):
    def __init__(self, message: str, exit_code: int = 1) -> None:
        super().__init__(message)
        self.exit_code = exit_code


@dataclass
class _Watch:
    ticket: str
    uuid: str
    offset: int
    scanned: int
    path: Path | None = None
    search_after: float | None = None


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        _dispatch(args)
    except HelperError as error:
        print(f"linear-agent-helper: {error}", file=sys.stderr)
        return error.exit_code
    except (OSError, tern.TernError) as error:
        print(f"linear-agent-helper: {error}", file=sys.stderr)
        return 1
    return 0


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="linear-agent-helper")
    commands = parser.add_subparsers(dest="command", required=True)
    for name, params in COMMANDS:
        command = commands.add_parser(name)
        for param in params:
            command.add_argument(param)
    return parser


def _dispatch(args: argparse.Namespace) -> None:
    command: str = args.command
    if command == "ls":
        print(json.dumps(tern.ls()))
        return
    config = _load()
    match command:
        case "prepare":
            ticket = _ticket(config, args.ticket)
            project = _project(config, args.project)
            slug = _matching(SLUG, args.slug, "slug")
            print(json.dumps(_prepare(ticket, project, slug)))
        case "start":
            ticket = _ticket(config, args.ticket)
            project = _project(config, args.project)
            session_uuid = _matching(SESSION_UUID, args.uuid, "session id")
            memory_max = _matching(MEMORY_MAX, args.memory_max, "memory_max")
            print(_start(ticket, project, session_uuid, memory_max))
        case "restore":
            ticket = _ticket(config, args.ticket)
            project = _project(config, args.project)
            session_uuid = _matching(SESSION_UUID, args.uuid, "session id")
            memory_max = _matching(MEMORY_MAX, args.memory_max, "memory_max")
            print(_restore(ticket, project, session_uuid, memory_max))
        case "send":
            ticket = _ticket(config, args.ticket)
            session_uuid = _matching(SESSION_UUID, args.uuid, "session id")
            block = _owned_block(ticket, args.block)
            message = sys.stdin.read()
            if message == "":
                raise HelperError("message on stdin is empty", 2)
            _deliver(ticket, block, session_uuid, message)
        case "stop":
            ticket = _ticket(config, args.ticket)
            tern.send_keys(_owned_block(ticket, args.block), "Escape")
        case "outputs":
            ticket = _ticket(config, args.ticket)
            since = int(_matching(NON_NEGATIVE, args.since_epoch, "since_epoch"))
            print(json.dumps(_outputs(ticket, since)))
        case "watch":
            _watch(config, sys.stdin, sys.stdout)
        case "cleanup":
            ticket = _ticket(config, args.ticket)
            project = _project(config, args.project)
            _cleanup(ticket, project)


def _load() -> AgentsConfig:
    try:
        return load_config(CONFIG_PATH)
    except (ConfigError, OSError) as error:
        raise HelperError(f"config: {error}") from error


def _matching(pattern: re.Pattern[str], value: str, what: str) -> str:
    if pattern.fullmatch(value) is None:
        raise HelperError(f"invalid {what}: {value}", 2)
    return value


def _ticket(config: AgentsConfig, value: str) -> str:
    return _matching(config.ticket_pattern(), value, "ticket")


def _project(config: AgentsConfig, name: str) -> ProjectSpec:
    spec = config.projects.get(name)
    if spec is None:
        raise HelperError(f"unknown project: {name}", 2)
    return spec


def _owned_block(ticket: str, value: str) -> str:
    block = _matching(BLOCK, value, "block")
    if block not in tern.session_blocks(ticket):
        raise HelperError(f"block {block} does not belong to {ticket}", 5)
    return block


def _agent_root() -> Path:
    return Path.home() / "linear-agents"


@contextlib.contextmanager
def _repo_lock(name: str) -> Iterator[None]:
    lock_dir = Path(os.environ["XDG_RUNTIME_DIR"]) / "linear-agents"
    lock_dir.mkdir(mode=0o700, exist_ok=True)
    descriptor = os.open(lock_dir / f"{name}.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def _sandboxed(project: str, *argv: str) -> list[str]:
    return [SANDBOX, project, *argv]


def _git(project: str, *args: str) -> list[str]:
    return _sandboxed(project, GIT, *args)


def _run(argv: list[str]) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            argv,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=GIT_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise HelperError(f"{argv[0]}: {error}") from error


def _checked(argv: list[str]) -> None:
    completed = _run(argv)
    if completed.returncode != 0:
        raise HelperError(f"{argv[0]} failed: {completed.stderr.strip()}")


def _prepare(ticket: str, project: ProjectSpec, slug: str) -> dict[str, object]:
    root = _agent_root() / "worktrees" / ticket
    repos_root = _agent_root() / "repos"
    branch = f"{ticket.lower()}-{slug}"
    _checked(_sandboxed(project.name, MKDIR, "-p", str(root), str(repos_root)))
    repo_paths: dict[str, str] = {}
    branches: dict[str, str] = {}
    for repo in project.repos:
        clone = repos_root / repo.name
        worktree = root / repo.key
        with _repo_lock(repo.name):
            if not clone.exists():
                _checked(
                    _git(
                        project.name,
                        "-c",
                        "credential.helper=",
                        "-c",
                        "credential.helper=!gh auth git-credential",
                        "clone",
                        f"https://github.com/{repo.repo}.git",
                        str(clone),
                    )
                )
            _checked(_git(project.name, "-C", str(clone), "fetch", "origin"))
            if not worktree.exists():
                _add_worktree(project.name, clone, branch, worktree)
        repo_paths[repo.key] = str(worktree)
        branches[repo.key] = branch
    return {"root": str(root), "repos": repo_paths, "branches": branches}


def _add_worktree(project: str, clone: Path, branch: str, worktree: Path) -> None:
    known = _run(_git(project, "-C", str(clone), "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"))
    if known.returncode == 0:
        _checked(_git(project, "-C", str(clone), "worktree", "add", str(worktree), branch))
    else:
        _checked(_git(project, "-C", str(clone), "worktree", "add", "-b", branch, str(worktree), "origin/HEAD"))


def _kill_ticket_session(ticket: str) -> None:
    if not tern.session_exists(ticket):
        return
    try:
        tern.kill_session(ticket)
    except tern.TernError:
        if tern.session_blocks(ticket):
            raise
        LOG.warning("tern kill session %s failed with no blocks left; continuing", ticket, exc_info=True)


def _cleanup(ticket: str, project: ProjectSpec) -> None:
    _kill_ticket_session(ticket)
    root = _agent_root() / "worktrees" / ticket
    for repo in project.repos:
        _remove_repo_worktree(ticket, root, repo, project.name)
    if root.is_symlink() or root.exists():
        _checked(_sandboxed(project.name, RM, "-rf", "--", str(root)))


def _remove_repo_worktree(ticket: str, root: Path, repo: RepoSpec, project: str) -> None:
    clone = _agent_root() / "repos" / repo.name
    if not clone.is_dir():
        return
    with _repo_lock(repo.name):
        _checked(_git(project, "-C", str(clone), "worktree", "prune"))
        worktree = root / repo.key
        if worktree.exists():
            _checked(_git(project, "-C", str(clone), "worktree", "remove", "--force", str(worktree)))
        for branch in _ticket_branches(project, clone, ticket):
            _checked(_git(project, "-C", str(clone), "branch", "-D", branch))


def _ticket_branches(project: str, clone: Path, ticket: str) -> list[str]:
    completed = _run(_git(project, "-C", str(clone), "for-each-ref", "--format=%(refname:short)", f"refs/heads/{ticket.lower()}-*"))
    if completed.returncode != 0:
        raise HelperError(f"git for-each-ref failed: {completed.stderr.strip()}")
    return [line for line in completed.stdout.splitlines() if line]


def _start(ticket: str, project: ProjectSpec, session_uuid: str, memory_max: str) -> str:
    prompt = PROMPT_DIR / ticket / "prompt.md"
    omp = ["omp", "--session-id", session_uuid, "--append-system-prompt", RULES, f"@{prompt}"]
    return _open_block(ticket, project, memory_max, omp, session_uuid)


def _restore(ticket: str, project: ProjectSpec, session_uuid: str, memory_max: str) -> str:
    session_file = _session_file(session_uuid)
    if session_file is None:
        raise HelperError(f"no session file for {session_uuid}", 3)
    omp = ["omp", "--restore", str(session_file), "--append-system-prompt", RULES]
    return _open_block(ticket, project, memory_max, omp, session_uuid)


def _open_block(ticket: str, project: ProjectSpec, memory_max: str, omp: list[str], session_uuid: str) -> str:
    root = _agent_root() / "worktrees" / ticket
    if not root.is_dir():
        raise HelperError(f"{ticket} has no worktrees; run prepare first")
    argv = [
        "systemd-run",
        "--user",
        "--scope",
        "--collect",
        "--quiet",
        "-p",
        f"MemoryMax={memory_max}",
        "--unit",
        f"linear-{ticket.lower()}-{session_uuid[:8]}-{int(time.time())}",
        SANDBOX,
        project.name,
        *omp,
    ]
    _kill_ticket_session(ticket)
    block = tern.new_session(ticket, str(root), argv)
    if not _block_listed(ticket, block):
        raise HelperError(f"tern block {block} is not listed under {ticket}", 4)
    return block


def _block_listed(ticket: str, block: str) -> bool:
    deadline = time.monotonic() + BLOCK_LISTED_TIMEOUT_S
    while block not in tern.session_blocks(ticket):
        if time.monotonic() >= deadline:
            return False
        time.sleep(POLL_S)
    return True


def _open_dir(path: Path) -> int | None:
    descriptor = os.open(Path.home(), os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    for name in path.relative_to(Path.home()).parts:
        try:
            child = os.open(name, DIRECTORY_FLAGS, dir_fd=descriptor)
        except OSError as error:
            os.close(descriptor)
            if error.errno in SKIPPED_OPEN_ERRORS:
                return None
            raise
        os.close(descriptor)
        descriptor = child
    return descriptor


def _open_regular_at(directory: int, name: str) -> BinaryIO | None:
    try:
        descriptor = os.open(name, FILE_FLAGS, dir_fd=directory)
    except OSError as error:
        if error.errno in SKIPPED_OPEN_ERRORS:
            return None
        raise
    handle = os.fdopen(descriptor, "rb")
    if not stat.S_ISREG(os.fstat(descriptor).st_mode):
        handle.close()
        return None
    return handle


def _open_regular(path: Path) -> BinaryIO | None:
    directory = _open_dir(path.parent)
    if directory is None:
        return None
    try:
        return _open_regular_at(directory, path.name)
    finally:
        os.close(directory)


def _session_candidates(sessions: Path) -> list[Path]:
    found: list[Path] = []
    pending: deque[tuple[Path, int]] = deque([(sessions, 0)])
    scanned = 0
    while pending:
        directory, depth = pending.popleft()
        descriptor = _open_dir(directory)
        if descriptor is None:
            continue
        try:
            with os.scandir(descriptor) as entries:
                for entry in entries:
                    scanned += 1
                    if scanned > SESSION_SEARCH_ENTRIES:
                        return found
                    child = directory / entry.name
                    if entry.is_dir(follow_symlinks=False) and depth + 1 < SESSION_SEARCH_DEPTH:
                        pending.append((child, depth + 1))
                    elif entry.name.endswith(".jsonl") and entry.is_file(follow_symlinks=False):
                        found.append(child)
        finally:
            os.close(descriptor)
    return found


def _session_file(session_uuid: str) -> Path | None:
    sessions = Path.home() / ".omp" / "agent" / "sessions"
    for path in sorted(_session_candidates(sessions)):
        if session_uuid in path.name:
            return path
    return None


def _session_size(session_uuid: str) -> int:
    path = _session_file(session_uuid)
    if path is None:
        return 0
    handle = _open_regular(path)
    if handle is None:
        return 0
    with handle:
        return os.fstat(handle.fileno()).st_size


def _session_grew(session_uuid: str, before: int) -> bool:
    deadline = time.monotonic() + SUBMIT_CONFIRM_S
    while _session_size(session_uuid) <= before:
        if time.monotonic() >= deadline:
            return False
        time.sleep(SUBMIT_POLL_S)
    return True


def _deliver(ticket: str, block: str, session_uuid: str, message: str) -> None:
    before = _session_size(session_uuid)
    tern.send_paste(block, message)
    time.sleep(PASTE_SETTLE_S)
    for _ in range(SUBMIT_ATTEMPTS):
        tern.send_keys(block, "Enter")
        if _session_grew(session_uuid, before):
            return
    raise HelperError(f"omp did not take the reply for {ticket}", 6)


def _outputs(ticket: str, since: int) -> list[dict[str, object]]:
    out_dir = _agent_root() / "worktrees" / ticket / ".linear" / "out"
    directory = _open_dir(out_dir)
    if directory is None:
        return []
    try:
        outputs: list[dict[str, object]] = []
        total = 0
        for mtime_ns, name in sorted(_fresh_pngs(directory, since)):
            if len(outputs) == MAX_OUTPUT_FILES:
                break
            handle = _open_regular_at(directory, name)
            if handle is None:
                continue
            with handle:
                size = os.fstat(handle.fileno()).st_size
                if total + size > MAX_OUTPUTS_BYTES:
                    break
                data = handle.read(size)
            total += size
            outputs.append({"name": name, "mtime_ns": mtime_ns, "base64": base64.b64encode(data).decode("ascii")})
        return outputs
    finally:
        os.close(directory)


def _fresh_pngs(directory: int, since: int) -> list[tuple[int, str]]:
    candidates: list[tuple[int, str]] = []
    with os.scandir(directory) as entries:
        for entry in entries:
            if Path(entry.name).suffix != ".png":
                continue
            info = entry.stat(follow_symlinks=False)
            if stat.S_ISREG(info.st_mode) and since < info.st_mtime_ns and info.st_size <= MAX_OUTPUT_BYTES:
                candidates.append((info.st_mtime_ns, entry.name))
    return candidates


def _pump(stream: TextIO, lines: queue.Queue[str | None]) -> None:
    for line in stream:
        lines.put(line)
    lines.put(None)


def _collect(lines: queue.Queue[str | None]) -> tuple[list[str], bool]:
    pending: list[str] = []
    timeout = POLL_S
    while True:
        try:
            item = lines.get(timeout=timeout)
        except queue.Empty:
            return pending, False
        if item is None:
            return pending, True
        pending.append(item)
        timeout = 0.0


def _watch(config: AgentsConfig, stdin: TextIO, stdout: TextIO) -> None:
    lines: queue.Queue[str | None] = queue.Queue()
    threading.Thread(target=_pump, args=(stdin, lines), daemon=True).start()
    watches: dict[str, _Watch] = {}
    closed = False
    while not closed:
        pending, closed = _collect(lines)
        for line in pending:
            _apply_op(config, line, watches)
        _poll(watches, stdout)


def _apply_op(config: AgentsConfig, line: str, watches: dict[str, _Watch]) -> None:
    decoded = _decode_object(line)
    op = _text(decoded, "op")
    ticket = _ticket(config, _text(decoded, "ticket"))
    if op == "unwatch":
        watches.pop(ticket, None)
    elif op == "watch":
        offset = _offset(decoded)
        session_uuid = _matching(SESSION_UUID, _text(decoded, "uuid"), "session id")
        watches[ticket] = _Watch(ticket, session_uuid, offset, offset)
    else:
        raise HelperError(f"unknown watch op: {op}", 2)


def _decode_object(line: str) -> dict[str, object]:
    try:
        decoded = json.loads(line)
    except json.JSONDecodeError as error:
        raise HelperError(f"watch op is not JSON: {error}", 2) from error
    if not isinstance(decoded, dict):
        raise HelperError("watch op must be a JSON object", 2)
    return decoded


def _text(decoded: dict[str, object], key: str) -> str:
    value = decoded.get(key)
    if not isinstance(value, str):
        raise HelperError(f"{key} must be a string", 2)
    return value


def _offset(decoded: dict[str, object]) -> int:
    value = decoded.get("offset")
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        raise HelperError("offset must be a non-negative integer", 2)
    return value


def _poll(watches: dict[str, _Watch], stdout: TextIO) -> None:
    budget = POLL_BUDGET_BYTES
    for watch in watches.values():
        if budget <= 0:
            break
        handle = _open_session(watch)
        if handle is None:
            continue
        with handle:
            texts = _drain(watch, handle, os.fstat(handle.fileno()).st_size, budget)
        for text in texts:
            stdout.write(text)
            budget -= len(text)
        stdout.flush()
    first = next(iter(watches), None)
    if first is not None:
        watches[first] = watches.pop(first)


def _open_session(watch: _Watch) -> BinaryIO | None:
    if watch.path is not None:
        handle = _open_regular(watch.path)
        if handle is not None:
            return handle
        watch.path = None
    if watch.search_after is not None and time.monotonic() < watch.search_after:
        return None
    watch.path = _session_file(watch.uuid)
    if watch.path is None:
        watch.search_after = time.monotonic() + SESSION_RETRY_S
        return None
    watch.search_after = None
    return _open_regular(watch.path)


def _drain(watch: _Watch, handle: BinaryIO, size: int, budget: int) -> list[str]:
    texts: list[str] = []
    used = 0
    while watch.offset < size and used < budget:
        record = _next_record(watch, handle, size)
        if record is None:
            break
        text = json.dumps(record) + "\n"
        texts.append(text)
        used += len(text)
    return texts


def _next_record(watch: _Watch, handle: BinaryIO, size: int) -> dict[str, object] | None:
    if watch.scanned == watch.offset:
        handle.seek(watch.offset)
        window = handle.read(min(MAX_LINE_BYTES + 1, size - watch.offset))
        end = window.find(b"\n")
        if end != -1:
            line = window[:end].decode("utf-8", errors="replace")
            watch.offset += end + 1
            watch.scanned = watch.offset
            return {"ticket": watch.ticket, "offset": watch.offset, "line": line}
        if len(window) <= MAX_LINE_BYTES:
            return None
        watch.scanned = watch.offset + len(window)
    newline = _find_newline(handle, watch.scanned, size)
    if newline is None:
        watch.scanned = size
        return None
    skipped = newline - watch.offset
    watch.offset = newline + 1
    watch.scanned = watch.offset
    return {"ticket": watch.ticket, "offset": watch.offset, "skipped": skipped}


def _find_newline(handle: BinaryIO, start: int, size: int) -> int | None:
    position = start
    while position < size:
        handle.seek(position)
        chunk = handle.read(min(SCAN_CHUNK_BYTES, size - position))
        if not chunk:
            return None
        end = chunk.find(b"\n")
        if end != -1:
            return position + end
        position += len(chunk)
    return None
