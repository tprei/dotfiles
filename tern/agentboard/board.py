#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Iterable, Iterator
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime
from html.parser import HTMLParser
from pathlib import Path
from typing import Any
from urllib.parse import quote

TAIL_BYTES = 32 * 1024
TEXT_LIMIT = 160
SUBAGENT_MAX_AGE_S = 3600
CLOSING_LINES = 4
HEADER_LINES = 4
TASK_LIMIT = 5
OPEN_TASK = {"pending", "in_progress"}
USER_STOPPED = "Interrupted by user"
OMP_DIED = "Previous OMP process exited before completing the turn."
GH_TIMEOUT_S = 25
GH_WORKERS = 6
REFRESH_ERROR = "Couldn't refresh pull requests"
NOT_SUBAGENT = re.compile(r"__advisor|changes|\d{4}-\d\d-\d\dT.*")
PR_FIELDS = "number,title,url,headRefName,isDraft,reviewDecision,statusCheckRollup"
FAILED = {"FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR"}
PASSED = {"SUCCESS", "NEUTRAL", "SKIPPED"}
ENDED = {"stop", "aborted", "error", "length"}

TAG = re.compile(r"([A-Z0-9][A-Z0-9-]{0,11}): (.+)")
TITLE_START = re.compile(r"[^\W_]|[\[(]")
OPENS_PR = re.compile(r"\bgh pr create\b|\bgt (?:stack )?(?:submit|ss)\b")
PR_URL = re.compile(r"(?:github\.com|app\.graphite\.dev/github/pr)/([\w.-]+/[\w.-]+)/(?:pull/)?(\d+)")
SCAN_MARKERS = (
    b"gh pr create",
    b"gt submit",
    b"gt ss",
    b"gt stack ",
    b'"skill-prompt"',
    b'"todo"',
    b'"user_todo_edit"',
    b'"reset_boundary"',
)
TOOL_RESULT = b'"toolResult"'
GITHUB_REMOTE = re.compile(r"github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$")
SENTENCE_END = re.compile(r"(?<=[.!?])\s+")

Json = dict[str, Any]


@dataclass
class Log:
    messages: list[Json] = field(default_factory=list)
    calls: dict[str, Json] = field(default_factory=dict)
    answered: set[str] = field(default_factory=set)
    approvals: dict[str, Json] = field(default_factory=dict)
    exited: bool = False
    cleared: bool = False
    last_at: float | None = None


@dataclass(frozen=True)
class Status:
    state: str
    text: str | None
    since: float | None


class QuestionParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.found: dict[str, str] = {}
        self._open: str | None = None
        self._text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        kind = "legend" if tag == "legend" else "heading" if re.fullmatch(r"h[1-6]|p", tag) else None
        if kind is not None and self._open is None:
            self._open = tag
            self._text = []

    def handle_endtag(self, tag: str) -> None:
        if tag != self._open:
            return
        text = " ".join("".join(self._text).split())
        kind = "legend" if tag == "legend" else "heading"
        if text:
            self.found.setdefault(kind, text)
        self._open = None

    def handle_data(self, data: str) -> None:
        if self._open is not None:
            self._text.append(data)


def shorten(text: str) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= TEXT_LIMIT else flat[: TEXT_LIMIT - 1].rstrip() + "…"


def epoch(stamp: object) -> float | None:
    if not isinstance(stamp, str):
        return None
    return datetime.fromisoformat(stamp).timestamp()


def plain(line: str) -> str:
    text = re.sub(r"^\s*(?:#{1,6}\s+|[-*+]\s+|\d+[.)]\s+|>\s*)", "", line)
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    return re.sub(r"\*\*|__|`|(?<!\w)[*_]|[*_](?!\w)", "", text).strip()


def parse_lines(lines: Iterable[bytes]) -> Iterator[Json]:
    for line in lines:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict):
            yield entry


def records(value: object) -> list[Json]:
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def parts(message: Json) -> list[Json]:
    return records(message.get("content"))


def build_log(entries: Iterable[Json]) -> Log:
    log = Log()
    for entry in entries:
        kind = entry.get("type")
        log.last_at = epoch(entry.get("timestamp")) or log.last_at
        if kind == "message" and isinstance(entry.get("message"), dict):
            log.exited = False
            add_message(log, {**entry["message"], "at": epoch(entry.get("timestamp"))})
        elif kind == "reset_boundary":
            log = Log(cleared=True)
        elif kind == "custom":
            add_custom(log, entry)
    return log


def add_message(log: Log, message: Json) -> None:
    role = message.get("role")
    if role not in ("user", "assistant", "toolResult"):
        return
    log.messages.append(message)
    if role == "user":
        log.calls = {}
        log.approvals = {}
    elif role == "toolResult":
        log.answered.add(str(message.get("toolCallId")))
        answered = message.get("toolCallId")
        log.approvals = {
            key: data for key, data in log.approvals.items() if answered not in (key, data.get("parentToolCallId"))
        }
    else:
        for part in parts(message):
            if part.get("type") == "toolCall":
                arguments = part.get("arguments")
                fields = arguments if isinstance(arguments, dict) else {}
                log.calls[str(part.get("id"))] = {
                    "name": part.get("name"),
                    "intent": part.get("intent") or fields.get("i"),
                    "html": fields.get("html"),
                    "at": message["at"],
                }


def add_custom(log: Log, entry: Json) -> None:
    custom = entry.get("customType")
    data = entry.get("data") if isinstance(entry.get("data"), dict) else {}
    assert isinstance(data, dict)
    call_id = str(data.get("toolCallId"))
    if custom == "session_exit":
        log.exited = True
    elif custom == "tool_approval_requested":
        log.approvals[call_id] = {**data, "at": epoch(entry.get("timestamp"))}
    elif custom == "tool_approval_resolved":
        log.approvals.pop(call_id, None)
    elif custom == "tool_execution_start":
        known = log.calls.pop(call_id, {"name": data.get("toolName"), "intent": None, "html": None})
        known["intent"] = data.get("intent") or known["intent"]
        known["at"] = epoch(entry.get("timestamp"))
        log.calls[call_id] = known


def read_log(path: Path) -> Log | None:
    try:
        size = path.stat().st_size
        handle = path.open("rb")
    except FileNotFoundError:
        return None
    with handle:
        window = TAIL_BYTES
        while True:
            start = max(0, size - window)
            handle.seek(start)
            lines = handle.read(size - start).split(b"\n")
            log = build_log(parse_lines(lines[1:] if start > 0 else lines))
            if start == 0 or log.cleared or last_assistant(log) is not None:
                return log
            window *= 4


def last_assistant(log: Log) -> Json | None:
    return next((message for message in reversed(log.messages) if message["role"] == "assistant"), None)


def assistant_lines(message: Json) -> list[str]:
    text = "\n".join(str(part.get("text", "")) for part in parts(message) if part.get("type") == "text")
    return [line for line in (plain(raw) for raw in text.splitlines()) if line]


def doing(log: Log) -> tuple[str | None, float | None]:
    if log.calls:
        call = list(log.calls.values())[-1]
        intent = call["intent"]
        return (shorten(intent) if isinstance(intent, str) and intent.strip() else None), call["at"]
    return None, log.messages[-1]["at"] if log.messages else None


def question_text(html: object) -> str:
    parser = QuestionParser()
    parser.feed(html if isinstance(html, str) else "")
    parser.close()
    return shorten(parser.found.get("legend") or parser.found.get("heading") or "Asking you a question")


def open_question(log: Log) -> Status | None:
    for call_id, call in log.calls.items():
        if call["name"] == "ask" and call_id not in log.answered:
            return Status("question", question_text(call["html"]), call["at"])
    return None


def closing_question(lines: list[str]) -> str | None:
    for line in reversed(lines[-CLOSING_LINES:]):
        for sentence in reversed(SENTENCE_END.split(line)):
            if sentence.endswith("?"):
                return sentence
    return None


def is_running(log: Log) -> bool:
    if log.exited or not log.messages:
        return False
    last = log.messages[-1]
    return last["role"] != "assistant" or last.get("stopReason") not in ENDED


def chat_status(log: Log | None, *, pane_working: bool, helpers_running: bool) -> Status:
    if log is None or not log.messages:
        return Status("idle" if log is not None and log.cleared else "starting", None, None)
    if log.approvals:
        call_id, data = next(iter(log.approvals.items()))
        text = data.get("reason") or log.calls.get(call_id, {}).get("intent") or f"Use {data.get('toolName')}"
        return Status("approval", shorten(text), data["at"])
    question = open_question(log)
    if question is not None:
        return question
    message = last_assistant(log)
    if pane_working or message is None or is_running(log):
        return Status("working", *doing(log))
    ended_by = message.get("errorMessage") if message.get("stopReason") == "aborted" else None
    if message.get("stopReason") == "error" or ended_by == OMP_DIED:
        reason = str(message.get("errorMessage") or "").strip()
        first = reason.splitlines()[0] if reason else "Stopped with an error"
        return Status("failed", shorten(first), message["at"])
    lines = assistant_lines(message)
    asked = closing_question(lines) if message.get("stopReason") == "stop" else None
    if asked is not None:
        return Status("question", shorten(asked), message["at"])
    if helpers_running:
        return Status("working", *doing(log))
    state = "stopped" if ended_by == USER_STOPPED else "idle"
    return Status(state, shorten(lines[0]) if lines else None, message["at"])


def created_at(session: Path) -> float | None:
    try:
        with session.open("rb") as handle:
            head = [handle.readline() for _ in range(HEADER_LINES)]
    except FileNotFoundError:
        return None
    return next((epoch(entry.get("timestamp")) for entry in parse_lines(head) if entry.get("type") == "session"), None)


def subagent_logs(session: Path) -> list[Path]:
    folder = session.with_suffix("")
    if not folder.is_dir():
        return []
    return sorted(path for path in folder.glob("*.jsonl") if NOT_SUBAGENT.fullmatch(path.stem) is None)


def running_helpers(logs: Iterable[Path], now: float, created: float | None) -> list[Json]:
    earliest = max(now - SUBAGENT_MAX_AGE_S, created or 0)
    helpers: list[Json] = []
    for path in logs:
        try:
            touched = path.stat().st_mtime
        except FileNotFoundError:
            continue
        log = read_log(path) if touched >= earliest else None
        if log is not None and is_running(log) and (log.last_at or 0) >= earliest:
            text, since = doing(log)
            helpers.append({"name": path.stem, "text": text, "since": since})
    return sorted(helpers, key=lambda helper: (helper["since"] or now, helper["name"]))


def split_title(raw: str) -> tuple[str | None, str]:
    clean = raw.encode("utf-8", "replace").decode("utf-8")
    start = next((match.start() for match in TITLE_START.finditer(clean) if clean[match.start()].isprintable()), 0)
    title = " ".join(clean[start:].split())
    match = TAG.fullmatch(title)
    return (match[1], match[2]) if match else (None, title)


def load_json(path: Path, default: Json) -> Json:
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
    except (FileNotFoundError, ValueError):
        return default
    return loaded if isinstance(loaded, dict) else default


def save_json(path: Path, value: Json) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, name = tempfile.mkstemp(dir=path.parent, prefix=path.name)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        json.dump(value, handle)
    os.replace(name, path)


def fresh_scan() -> Json:
    return {"offset": 0, "pending": [], "prs": [], "lead": False, "tasks": []}


def scan_log(path: Path, known: Json | None) -> Json:
    entry = known if known is not None and known.keys() == fresh_scan().keys() else fresh_scan()
    try:
        size = path.stat().st_size
    except FileNotFoundError:
        return entry
    if size < entry["offset"]:
        entry = fresh_scan()
    if size == entry["offset"]:
        return entry
    entry = {**entry, "pending": list(entry["pending"]), "prs": list(entry["prs"])}
    with path.open("rb") as handle:
        handle.seek(entry["offset"])
        for line in handle:
            if not line.endswith(b"\n"):
                break
            entry["offset"] += len(line)
            if any(marker in line for marker in SCAN_MARKERS) or (entry["pending"] and TOOL_RESULT in line):
                for parsed in parse_lines([line]):
                    collect_line(entry, parsed)
    return entry


def collect_prs(entry: Json, pending: list[str], found: list[list[Any]]) -> None:
    message = entry.get("message")
    if not isinstance(message, dict):
        return
    if message.get("role") == "assistant":
        for part in parts(message):
            arguments = part.get("arguments")
            command = arguments.get("command") if isinstance(arguments, dict) else None
            if part.get("name") == "bash" and OPENS_PR.search(str(command)):
                pending.append(str(part.get("id")))
    elif message.get("role") == "toolResult" and message.get("toolCallId") in pending:
        pending.remove(message["toolCallId"])
        for repo, number in PR_URL.findall(json.dumps(message.get("content"))):
            if [repo, int(number)] not in found:
                found.append([repo, int(number)])


def collect_line(scan: Json, parsed: Json) -> None:
    collect_prs(parsed, scan["pending"], scan["prs"])
    kind = parsed.get("type")
    if kind == "custom_message":
        collect_lead(scan, parsed)
    elif kind == "message":
        collect_todo(scan, parsed)
    elif kind == "custom" and parsed.get("customType") == "user_todo_edit":
        set_tasks(scan, parsed.get("data"))
    elif kind == "reset_boundary":
        scan["lead"] = False
        scan["tasks"] = []


def collect_lead(scan: Json, parsed: Json) -> None:
    details = parsed.get("details")
    if parsed.get("customType") == "skill-prompt" and isinstance(details, dict) and details.get("name") == "lead":
        scan["lead"] = True


def collect_todo(scan: Json, parsed: Json) -> None:
    message = parsed.get("message")
    if not isinstance(message, dict) or message.get("role") != "toolResult" or message.get("toolName") != "todo":
        return
    set_tasks(scan, message.get("details"))


def set_tasks(scan: Json, todo: object) -> None:
    phases = todo.get("phases") if isinstance(todo, dict) else None
    if isinstance(phases, list):
        scan["tasks"] = open_tasks(phases)


def open_tasks(phases: list[Any]) -> list[str]:
    found = [
        task["content"]
        for phase in records(phases)
        for task in records(phase.get("tasks"))
        if task.get("status") in OPEN_TASK and isinstance(task.get("content"), str)
    ]
    return found[:TASK_LIMIT]


def inspect() -> Json:
    done = subprocess.run(["tern", "inspect", "--json"], capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise SystemExit(done.stderr.strip() or "tern inspect failed")
    loaded = json.loads(done.stdout)
    assert isinstance(loaded, dict)
    return loaded


def chat_panes(inspected: Json) -> list[tuple[Json, Json]]:
    panes = {pane["pane"]: pane for pane in inspected["panes"] if pane.get("omp_session_file")}
    return [
        (session, panes[block["id"]])
        for session in inspected["sessions"]
        for tab in session["tabs"]
        for block in tab["blocks"]
        if block["id"] in panes
    ]


def pr_out(repo: str, pr: Json) -> Json:
    slug = re.sub(r"[^A-Za-z0-9]", "-", repo)
    return {
        "key": f"pr-{slug}-{pr['number']}",
        "repo": repo,
        "number": pr["number"],
        "title": pr["title"],
        "url": pr["url"],
        "state": pr["state"],
    }


def chat_link(pane: int, session: Path, host: str) -> str:
    return f"tern://omp?v=1&pane={pane}&session={quote(str(session), safe='')}&host={quote(host, safe='')}"


def new_epic(key: str, folder: Json) -> Json:
    return {
        "key": key,
        "name": folder["name"],
        "folder": str(folder["id"]),
        "cwd": None,
        "chats": [],
        "prs": [],
        "lead": None,
        "tasks": [],
    }


def snapshot(data: Path, now: float) -> Json:
    host = socket.gethostname().split(".")[0]
    scans = load_json(data / "scan.json", {})
    cached = load_json(data / "prs.json", {"repos": {}, "cwds": {}, "error": None})
    kept: Json = {}
    epics: dict[str, Json] = {}
    claims: dict[str, set[tuple[str, int]]] = {}
    for folder, pane in chat_panes(inspect()):
        name = folder["name"]
        session = Path(pane["omp_session_file"])
        subagents = subagent_logs(session)
        helpers = running_helpers(subagents, now, created_at(session))
        status = chat_status(
            read_log(session), pane_working=pane.get("working") is True, helpers_running=bool(helpers)
        )
        tag, title = split_title(pane["title"])
        epic = epics.setdefault(name, new_epic(f"epic-{len(epics) + 1}", folder))
        if epic["cwd"] is None and pane.get("cwd") and Path(pane["cwd"]).is_dir():
            epic["cwd"] = pane["cwd"]
        chat: Json = {
            "key": f"chat-{pane['pane']}",
            "link": chat_link(pane["pane"], session, host),
            "tag": tag,
            "title": title,
            "state": status.state,
            "text": status.text,
            "since": status.since,
            "agents": helpers,
            "cwd": pane.get("cwd"),
            "session": str(session),
        }
        claimed = claims.setdefault(name, set())
        for path in [session, *subagents]:
            kept[str(path)] = scan_log(path, scans.get(str(path)))
            claimed.update((repo, number) for repo, number in kept[str(path)]["prs"])
        scanned = kept[str(session)]
        if scanned["lead"] and epic["lead"] is None:
            epic["lead"] = chat["key"]
            epic["tasks"] = scanned["tasks"]
            epic["chats"].insert(0, chat)
        else:
            epic["chats"].append(chat)
        checkout = cached["cwds"].get(pane.get("cwd"))
        if checkout is not None:
            listed = cached["repos"].get(checkout["repo"], [])
            claimed.update((checkout["repo"], pr["number"]) for pr in listed if pr["head"] == checkout["branch"])
    if kept != scans:
        save_json(data / "scan.json", kept)
    others = assign_prs(epics, claims, cached["repos"])
    return {"now": int(now), "epics": list(epics.values()), "other_prs": others, "prs_error": cached["error"]}


def epic_of(data: Path, pane: str, now: float) -> Json | None:
    epics: list[Json] = snapshot(data, now)["epics"]
    own = next((epic for epic in epics if any(chat["key"] == f"chat-{pane}" for chat in epic["chats"])), None)
    if own is None:
        return None
    others = [{"name": epic["name"], "tasks": epic["tasks"]} for epic in epics if epic is not own and epic["tasks"]]
    return {**own, "other_epics": others}


def assign_prs(epics: dict[str, Json], claims: dict[str, set[tuple[str, int]]], repos: Json) -> list[Json]:
    others: list[Json] = []
    for repo in sorted(repos):
        unclaimed: list[Json] = []
        for pr in sorted(repos[repo], key=lambda item: -int(item["number"])):
            owner = next((name for name in epics if (repo, pr["number"]) in claims[name]), None)
            (unclaimed if owner is None else epics[owner]["prs"]).append(pr_out(repo, pr))
        if unclaimed:
            others.append({"key": f"repo-{len(others) + 1}", "repo": repo, "prs": unclaimed})
    return others


def git_output(cwd: str, *args: str) -> str | None:
    done = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True, check=False)
    return done.stdout.strip() if done.returncode == 0 else None


def checkout_of(cwd: str) -> Json | None:
    remote = git_output(cwd, "remote", "get-url", "origin")
    match = GITHUB_REMOTE.search(remote or "")
    if match is None:
        return None
    return {"repo": match[1], "branch": git_output(cwd, "symbolic-ref", "--quiet", "--short", "HEAD")}


def check_state(check: Json) -> str:
    if check.get("__typename") == "StatusContext":
        outcome = str(check.get("state") or "").upper()
    elif str(check.get("status") or "").upper() != "COMPLETED":
        return "running"
    else:
        outcome = str(check.get("conclusion") or "").upper()
    if outcome in FAILED:
        return "fail"
    if outcome in PASSED:
        return "pass"
    return "running" if check.get("__typename") == "StatusContext" else "skipped"


def pr_state(pr: Json) -> str:
    checks = {check_state(check) for check in pr["statusCheckRollup"] or []}
    if pr["isDraft"]:
        return "draft"
    if "fail" in checks:
        return "failing"
    if pr["reviewDecision"] == "CHANGES_REQUESTED":
        return "changes"
    return "running" if "running" in checks else "ready"


def list_prs(repo: str) -> list[Json] | None:
    command = ["gh", "pr", "list", "--repo", repo, "--author", "@me", "--state", "open", "--limit", "100"]
    try:
        done = subprocess.run(
            [*command, "--json", PR_FIELDS],
            env={**os.environ, "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"},
            timeout=GH_TIMEOUT_S,
            capture_output=True,
            text=True,
            check=False,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return None
    if done.returncode != 0:
        return None
    return [
        {"number": pr["number"], "title": pr["title"], "url": pr["url"], "head": pr["headRefName"], "state": pr_state(pr)}
        for pr in json.loads(done.stdout)
    ]


def refresh_prs(data: Path) -> None:
    path = data / "prs.json"
    previous = load_json(path, {"repos": {}})["repos"]
    cwds = {pane["cwd"]: None for _folder, pane in chat_panes(inspect()) if pane.get("cwd")}
    checkouts = {cwd: found for cwd in cwds if (found := checkout_of(cwd)) is not None}
    names = sorted({found["repo"] for found in checkouts.values()})
    with ThreadPoolExecutor(max_workers=GH_WORKERS) as pool:
        fetched = dict(zip(names, pool.map(list_prs, names)))
    repos = {name: previous.get(name, []) if prs is None else prs for name, prs in fetched.items()}
    error = REFRESH_ERROR if None in fetched.values() else None
    save_json(path, {"repos": repos, "cwds": checkouts, "error": error})


def main() -> int:
    data = Path(os.environ.get("TERN_PLUGIN_DATA") or Path.home() / ".local/state/tern/plugin-data/agentboard")
    if sys.argv[1:] == ["snapshot"]:
        print(json.dumps(snapshot(data, time.time())))
        return 0
    if sys.argv[1:] == ["refresh-prs"]:
        refresh_prs(data)
        return 0
    if sys.argv[1:] == ["epic"]:
        pane = os.environ.get("TERN_PANE")
        found = epic_of(data, pane, time.time()) if pane else None
        if found is None:
            raise SystemExit("This chat is not in a Tern folder")
        print(json.dumps(found, indent=2))
        return 0
    raise SystemExit("usage: board.py snapshot|refresh-prs|epic")


if __name__ == "__main__":
    raise SystemExit(main())
