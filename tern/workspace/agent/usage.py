#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import sys
from bisect import bisect_right
from datetime import datetime

PROC = "/proc"
SESSION_SUFFIX = ".jsonl"
BUFFER = 1 << 20
HEAD = 700
USAGE_WINDOW = 2000
TURNS = 40

MESSAGE = b'{"type":"message",'
MODEL_USAGE = b'{"type":"model_usage",'
COMPACTION = b'{"type":"compaction",'
EFFORT = b'{"type":"thinking_level_change",'
ROLE = b'"message":{"role":"'
USAGE = b'"usage":{'
MODEL = b'"model":"'
STAMP = b'"timestamp":"'

DECODER = json.JSONDecoder()


class PaneError(Exception):
    pass


class Spend:
    def __init__(self) -> None:
        self.cost = 0.0
        self.total_tokens = 0
        self.input = 0
        self.output = 0
        self.cache_read = 0
        self.cache_write = 0
        self.requests = 0
        self.models: dict[str, list] = {}
        self.records: list[tuple[bytes, float]] = []

    def add(self, stamp: bytes, model: str, usage: dict) -> float:
        cost = (usage.get("cost") or {}).get("total") or 0.0
        tokens = usage.get("totalTokens") or 0
        self.cost += cost
        self.total_tokens += tokens
        self.input += usage.get("input") or 0
        self.output += usage.get("output") or 0
        self.cache_read += usage.get("cacheRead") or 0
        self.cache_write += usage.get("cacheWrite") or 0
        self.requests += 1
        entry = self.models.get(model)
        if entry is None:
            self.models[model] = [cost, tokens]
        else:
            entry[0] += cost
            entry[1] += tokens
        self.records.append((stamp, cost))
        return cost


def stamp_of(line: bytes) -> bytes:
    start = line.find(STAMP, 0, HEAD)
    if start < 0:
        return b""
    start += len(STAMP)
    end = line.find(b'"', start)
    return line[start:end]


def millis(stamp: bytes) -> int:
    if not stamp:
        return 0
    return round(datetime.strptime(stamp.decode(), "%Y-%m-%dT%H:%M:%S.%f%z").timestamp() * 1000)


def entry_of(line: bytes) -> dict | None:
    try:
        decoded = json.loads(line)
    except ValueError:
        return None
    return decoded if isinstance(decoded, dict) else None


def role_of(line: bytes) -> bytes:
    start = line.find(ROLE, 0, HEAD)
    if start < 0:
        return b""
    start += len(ROLE)
    return line[start : line.find(b'"', start)]


def reply_usage(line: bytes) -> tuple[str, dict] | None:
    at = line.rfind(USAGE)
    if at < 0:
        return None
    start = at + len(USAGE) - 1
    try:
        usage, _ = DECODER.raw_decode(line[start : start + USAGE_WINDOW].decode("utf-8", "replace"))
    except ValueError:
        return None
    model = "unknown"
    named = line.rfind(MODEL, 0, at)
    if named >= 0:
        named += len(MODEL)
        model = line[named : line.find(b'"', named)].decode("utf-8", "replace")
    return model, usage


def side_usage(line: bytes) -> tuple[str, dict] | None:
    entry = entry_of(line)
    if entry is None or not isinstance(entry.get("usage"), dict):
        return None
    return entry.get("model") or "unknown", entry["usage"]


def scan_sub(path: str, spend: Spend) -> str | None:
    model = None
    with open(path, "rb", buffering=BUFFER) as handle:
        for line in handle:
            if not line.endswith(b"\n"):
                break
            if line.startswith(MESSAGE):
                if role_of(line) != b"assistant":
                    continue
                found = reply_usage(line)
                if found is None:
                    continue
                model = found[0]
            elif line.startswith(MODEL_USAGE):
                found = side_usage(line)
                if found is None:
                    continue
            else:
                continue
            spend.add(stamp_of(line), found[0], found[1])
    return model


def sub_files(path: str) -> list[tuple[str, str]]:
    base = path.removesuffix(SESSION_SUFFIX)
    found = []
    for directory, _, names in os.walk(base):
        for name in names:
            if name.endswith(SESSION_SUFFIX):
                full = os.path.join(directory, name)
                label = os.path.relpath(full, base)[: -len(SESSION_SUFFIX)].replace(os.sep, ".")
                found.append((label, full))
    return sorted(found)


def todo_phases(line: bytes | None) -> list:
    if line is None:
        return []
    entry = entry_of(line)
    if entry is None:
        return []
    phases = []
    for phase in entry["message"]["details"]["phases"]:
        tasks = []
        for task in phase.get("tasks") or []:
            status = task.get("status")
            if status not in ("in_progress", "completed", "abandoned"):
                status = "pending"
            tasks.append({"text": task.get("content") or "", "status": status})
        phases.append({"name": phase.get("name") or "", "tasks": tasks})
    return phases


def detail(path: str) -> dict:
    main = Spend()
    context = 0
    compactions = 0
    effort = None
    started = b""
    latest = b""
    todo = None
    starts: list[bytes] = []
    contexts: list[int] = []
    with open(path, "rb", buffering=BUFFER) as handle:
        for line in handle:
            if not line.endswith(b"\n"):
                break
            stamp = stamp_of(line)
            if stamp:
                latest = stamp
                started = started or stamp
            found = None
            if line.startswith(MESSAGE):
                role = role_of(line)
                if role == b"assistant":
                    found = reply_usage(line)
                    if found is not None and found[1].get("totalTokens"):
                        context = found[1]["totalTokens"]
                        if contexts:
                            contexts[-1] = context
                elif role == b"user":
                    starts.append(stamp)
                    contexts.append(context)
                elif role == b"toolResult" and line.find(b'"toolName":"todo"', 0, HEAD) >= 0 and b'"phases":[' in line:
                    todo = line
            elif line.startswith(MODEL_USAGE):
                found = side_usage(line)
            elif line.startswith(COMPACTION):
                entry = entry_of(line)
                if entry is not None:
                    compactions += 1
                    after = entry.get("tokensAfter")
                    if after is not None:
                        context = after
                        if contexts:
                            contexts[-1] = context
            elif line.startswith(EFFORT):
                entry = entry_of(line)
                if entry is not None:
                    effort = entry.get("thinkingLevel")
            if found is not None:
                main.add(stamp, found[0], found[1])

    total = Spend()
    subs = []
    for label, full in sub_files(path):
        spend = Spend()
        model = scan_sub(full, spend)
        subs.append({"name": label, "model": model, "cost": spend.cost, "tokens": spend.total_tokens})
        total.cost += spend.cost
        total.input += spend.input
        total.output += spend.output
        total.cache_read += spend.cache_read
        total.cache_write += spend.cache_write
        total.requests += spend.requests
        total.records += spend.records
        for name, (cost, tokens) in spend.models.items():
            entry = total.models.setdefault(name, [0.0, 0])
            entry[0] += cost
            entry[1] += tokens

    turns = [0.0] * len(starts)
    for stamp, cost in main.records + total.records:
        index = bisect_right(starts, stamp) - 1
        if index >= 0:
            turns[index] += cost

    models = dict(total.models)
    for name, (cost, tokens) in main.models.items():
        held = models.get(name, [0.0, 0])
        models[name] = [held[0] + cost, held[1] + tokens]

    return {
        "context_tokens": context,
        "cost": {"total": main.cost + total.cost, "main": main.cost, "subagents": total.cost},
        "tokens": {
            "input": main.input + total.input,
            "output": main.output + total.output,
            "cache_read": main.cache_read + total.cache_read,
            "cache_write": main.cache_write + total.cache_write,
        },
        "requests": main.requests + total.requests,
        "compactions": compactions,
        "effort": effort,
        "started_ms": millis(started),
        "updated_ms": millis(latest),
        "turns": [{"cost": cost, "context": closing} for cost, closing in zip(turns, contexts)][-TURNS:],
        "models": [
            {"name": name, "cost": cost, "tokens": tokens}
            for name, (cost, tokens) in sorted(models.items(), key=lambda item: (-item[1][0], item[0]))
        ],
        "subs": sorted(subs, key=lambda sub: (-sub["cost"], sub["name"])),
        "todos": todo_phases(todo),
    }


def pane_chats(pane: int) -> list[list[str]]:
    if __file__ == "<stdin>":
        return []
    sys.dont_write_bytecode = True
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    import pane as panes

    return [
        panes.open_session_files(process)
        for process in panes.pane_processes(PROC, pane)
        if panes.is_interactive_omp(process)
    ]


def pane_session(pane: int) -> str:
    if not os.path.isdir(PROC):
        raise PaneError("This system cannot find a pane's chat without its session file")
    chats = pane_chats(pane)
    if len(chats) != 1:
        raise PaneError(f"Pane {pane} runs {len(chats)} omp chats, expected one")
    if len(chats[0]) != 1:
        raise PaneError(f"omp in pane {pane} has {len(chats[0])} session files open, expected one")
    return chats[0][0]


def report(key: str, pane: int | None) -> dict:
    try:
        path = key if pane is None else pane_session(pane)
        return {"key": key, **detail(path)}
    except FileNotFoundError:
        return {"key": key, "error": "The session file is not there"}
    except (OSError, PaneError) as error:
        return {"key": key, "error": str(error)}
    except (AttributeError, KeyError, TypeError, ValueError) as error:
        return {"key": key, "error": f"This session file has an entry in an unknown form ({type(error).__name__})"}


def main(argv: list[str]) -> int:
    sessions = []
    words = iter(argv)
    for word in words:
        if word == "--pane":
            pane = int(next(words))
            sessions.append(report(f"pane:{pane}", pane))
        else:
            sessions.append(report(word, None))
    json.dump({"v": 1, "sessions": sessions}, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
