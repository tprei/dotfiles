#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import math
import os
import sys
from collections.abc import Iterator
from datetime import UTC, datetime
from pathlib import Path
from typing import TypedDict


class UsageRecord(TypedDict):
    entry_id: str
    timestamp_ms: int
    provider: str
    model: str
    api: str
    tokens: int
    estimated_usd: float | None


class Collection(TypedDict):
    start_ms: int
    end_ms: int
    records: list[UsageRecord]
    issues: list[str]


class ProviderTotal(TypedDict):
    provider: str
    tokens: int
    estimated_usd: float
    unpriced_records: int
    unpriced_tokens: int
    unpriced_estimated_usd: float

class DayTotal(TypedDict):
    start_ms: int
    end_ms: int
    providers: list[ProviderTotal]
    tokens: int
    estimated_usd: float
    unpriced_records: int


class HourTotal(TypedDict):
    start_ms: int
    end_ms: int
    providers: list[ProviderTotal]
    tokens: int
    estimated_usd: float
    unpriced_records: int


class TokenSnapshot(TypedDict):
    start_ms: int
    end_ms: int
    providers: list[ProviderTotal]
    days: list[DayTotal]
    hours: list[HourTotal]
    sources_ok: list[str]
    issues: list[str]


DAY_MS = 86_400_000
HOUR_MS = 3_600_000
HOUR_BIN_COUNT = 24


_BASELINE_PROVIDERS = ("openai-codex", "anthropic", "google-antigravity", "opencode-go", "zai")
_DISPLAY_PROVIDERS = {"antigravity-cli": "google-antigravity"}
_TOKEN_BUCKETS = ("input", "output", "cacheRead", "cacheWrite")
_ORCHESTRATION_BUCKETS = ("input", "output", "cacheRead")
_UNPRICED_USD_PER_MTOK = {
    "gemini-3.8-flash": 0.1242,
    "glm-5.3": 0.3150,
}


class _UnreadableFile(Exception):
    pass


def _is_token_int(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def _is_number(value: object) -> bool:
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    )


def _nonempty(value: object) -> bool:
    return isinstance(value, str) and len(value) > 0


def _count_phrase(count: int, singular: str, plural: str | None = None) -> str:
    if count == 1:
        return f"{count} {singular}"
    return f"{count} {plural if plural is not None else singular + 's'}"


def _parse_iso_ms(value: object) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value) if math.isfinite(value) else None
    if not isinstance(value, str):
        return None
    text = value.strip()
    if text[-1:] in ("Z", "z"):
        text = text[:-1] + "+00:00"
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=UTC)
    return int(parsed.timestamp() * 1000)


def _session_roots(root: Path) -> list[Path]:
    roots = [root / "agent" / "sessions"]
    try:
        children = sorted(root.joinpath("profiles").iterdir(), key=lambda p: p.name)
    except OSError:
        children = []
    for child in children:
        if child.is_dir():
            roots.append(child / "agent" / "sessions")
    return roots




def _session_files(session_dirs: list[Path], dir_errors: list[OSError]) -> Iterator[Path]:
    seen: set[str] = set()
    for session_dir in sorted(session_dirs):
        for current, dirnames, filenames in os.walk(
            session_dir, followlinks=False, onerror=dir_errors.append
        ):
            dirnames[:] = sorted(dirnames)
            for name in sorted(filenames):
                if not name.lower().endswith(".jsonl"):
                    continue
                full = os.path.join(current, name)
                resolved = os.path.realpath(full)
                if resolved in seen:
                    continue
                seen.add(resolved)
                yield Path(full)


def _read_header(path: Path) -> tuple[bool, int]:
    checked = 0
    try:
        with open(path, "r", encoding="utf-8") as handle:
            for raw in handle:
                if not raw.strip():
                    continue
                checked += 1
                try:
                    entry = json.loads(raw)
                except ValueError:
                    return (False, 1)
                if not isinstance(entry, dict):
                    return (False, 1)
                if checked == 1 and entry.get("type") == "title":
                    continue
                return (entry.get("type") == "session", 0)
    except (OSError, UnicodeDecodeError):
        raise _UnreadableFile(path.name)
    return (False, 0)


def _candidate_fields(entry: dict) -> tuple | None:
    entry_type = entry.get("type")
    if entry_type == "message":
        message = entry.get("message")
        if not isinstance(message, dict) or message.get("role") != "assistant":
            return None
        usage = message.get("usage")
        if usage is None:
            return None
        numeric = message.get("timestamp")
        if _is_number(numeric) and numeric > 0:
            timestamp_ms = int(numeric)
        else:
            timestamp_ms = _parse_iso_ms(entry.get("timestamp"))
        return (
            entry.get("id"),
            message.get("provider"),
            message.get("model"),
            message.get("api"),
            usage,
            timestamp_ms,
        )
    if entry_type == "model_usage":
        usage = entry.get("usage")
        if usage is None:
            return None
        return (
            entry.get("id"),
            entry.get("provider"),
            entry.get("model"),
            entry.get("api"),
            usage,
            _parse_iso_ms(entry.get("timestamp")),
        )
    return None


def _resolve_tokens(usage: object) -> tuple[int, bool]:
    if not isinstance(usage, dict):
        return (0, False)
    total = usage.get("totalTokens")
    if total is not None:
        if _is_token_int(total):
            return (total, True)
        return (0, False)
    buckets: list[int] = []
    for key in _TOKEN_BUCKETS:
        value = usage.get(key)
        if value is None:
            continue
        if not _is_token_int(value):
            return (0, False)
        buckets.append(value)
    orchestration = usage.get("orchestration")
    if orchestration is not None:
        if not isinstance(orchestration, dict):
            return (0, False)
        for key in _ORCHESTRATION_BUCKETS:
            value = orchestration.get(key)
            if value is None:
                continue
            if not _is_token_int(value):
                return (0, False)
            buckets.append(value)
    if not buckets:
        return (0, False)
    return (sum(buckets), True)


def _resolve_cost(usage: dict, tokens: int) -> tuple[float | None, bool]:
    cost = usage.get("cost")
    if cost is None:
        total_cost = None
    elif isinstance(cost, dict):
        total_cost = cost.get("total")
    else:
        return (None, False)
    if total_cost is None:
        return (0.0 if tokens == 0 else None, True)
    if _is_number(total_cost):
        if total_cost > 0:
            return (float(total_cost), True)
        if total_cost == 0:
            return (0.0 if tokens == 0 else None, True)
        return (None, False)
    return (None, False)


def _build_record(
    entry: dict, start_ms: int, end_ms: int
) -> tuple[UsageRecord | None, str]:
    fields = _candidate_fields(entry)
    if fields is None:
        return (None, "ignore")
    entry_id, provider, model, api, usage, timestamp_ms = fields
    if timestamp_ms is None or timestamp_ms < start_ms or timestamp_ms >= end_ms:
        return (None, "ignore")
    if not (
        _nonempty(entry_id)
        and _nonempty(provider)
        and _nonempty(model)
        and _nonempty(api)
    ):
        return (None, "malformed")
    tokens, tokens_ok = _resolve_tokens(usage)
    if not tokens_ok:
        return (None, "malformed")
    estimated, cost_ok = _resolve_cost(usage, tokens)
    record: UsageRecord = {
        "entry_id": entry_id,
        "timestamp_ms": timestamp_ms,
        "provider": provider,
        "model": model,
        "api": api,
        "tokens": tokens,
        "estimated_usd": estimated,
    }
    return (record, "ok" if cost_ok else "bad-cost")


def _parse_line(
    text: str, start_ms: int, end_ms: int
) -> tuple[str, UsageRecord | None]:
    stripped = text.strip()
    if not stripped:
        return ("skip", None)
    whole = stripped[0] == "{" and stripped[-1] == "}"
    if whole and 'usage"' not in stripped and '"assistant"' not in stripped:
        return ("skip", None)
    try:
        entry = json.loads(stripped)
    except ValueError:
        return ("malformed-line", None)
    if not isinstance(entry, dict):
        return ("malformed-line", None)
    record, outcome = _build_record(entry, start_ms, end_ms)
    if outcome == "ignore":
        return ("skip", None)
    if outcome == "malformed":
        return ("malformed-record", None)
    return ("bad-cost" if outcome == "bad-cost" else "ok", record)


def _stream_records(
    path: Path, start_ms: int, end_ms: int
) -> tuple[list[UsageRecord], list[str]]:
    records: list[UsageRecord] = []
    bad_lines = 0
    bad_records = 0
    bad_costs = 0
    truncated = False
    unreadable = False

    def absorb(status: str, record: UsageRecord | None, final: bool) -> None:
        nonlocal bad_lines, bad_records, bad_costs, truncated
        if status == "ok":
            if record is not None:
                records.append(record)
        elif status == "bad-cost":
            if record is not None:
                records.append(record)
            bad_costs += 1
        elif status == "malformed-record":
            bad_records += 1
        elif status == "malformed-line":
            if final and not complete:
                truncated = True
            else:
                bad_lines += 1

    try:
        with open(path, "rb") as binary:
            binary.seek(0, os.SEEK_END)
            complete = True
            if binary.tell():
                binary.seek(-1, os.SEEK_END)
                complete = binary.read(1) == b"\n"
        with open(path, "r", encoding="utf-8") as handle:
            pending: str | None = None
            for raw in handle:
                if pending is not None:
                    absorb(*_parse_line(pending, start_ms, end_ms), False)
                pending = raw
            if pending is not None:
                absorb(*_parse_line(pending, start_ms, end_ms), True)
    except (OSError, UnicodeDecodeError):
        unreadable = True
    name = path.name
    file_issues: list[str] = []
    if unreadable:
        file_issues.append(f"unreadable file: {name}")
    if bad_lines:
        file_issues.append(f"{name}: {_count_phrase(bad_lines, 'malformed line')}")
    if truncated:
        file_issues.append(f"{name}: incomplete trailing line")
    if bad_records:
        file_issues.append(
            f"{name}: {_count_phrase(bad_records, 'malformed usage record')}"
        )
    if bad_costs:
        file_issues.append(f"{name}: {_count_phrase(bad_costs, 'record')} with invalid cost")
    return (records, file_issues)


def collect_usage(root: Path, start_ms: int, end_ms: int) -> Collection:
    root = Path(root)
    if not root.is_dir():
        return {
            "start_ms": start_ms,
            "end_ms": end_ms,
            "records": [],
            "issues": ["session root not found"],
        }
    session_dirs = [entry for entry in _session_roots(root) if entry.is_dir()]
    if not session_dirs:
        return {
            "start_ms": start_ms,
            "end_ms": end_ms,
            "records": [],
            "issues": ["no session directories found"],
        }
    records: list[UsageRecord] = []
    issues: list[str] = []
    dir_errors: list[OSError] = []
    for path in _session_files(session_dirs, dir_errors):
        try:
            if os.stat(path).st_mtime * 1000 < start_ms:
                continue
        except OSError:
            issues.append(f"unreadable file: {path.name}")
            continue
        try:
            is_session, bad_header = _read_header(path)
        except _UnreadableFile:
            issues.append(f"unreadable file: {path.name}")
            continue
        if bad_header:
            issues.append(
                f"{path.name}: {_count_phrase(bad_header, 'malformed line')}"
            )
        if not is_session:
            continue
        file_records, file_issues = _stream_records(path, start_ms, end_ms)
        records.extend(file_records)
        issues.extend(file_issues)
    bad_dirs = set()
    for error in dir_errors:
        filename = getattr(error, "filename", None)
        if isinstance(filename, str) and filename:
            bad_dirs.add(os.path.basename(filename) or filename)
    for name in sorted(bad_dirs):
        issues.append(f"unreadable directory: {name}")
    records.sort(
        key=lambda item: (
            item["timestamp_ms"],
            item["entry_id"],
            item["provider"],
            item["model"],
            item["api"],
        )
    )
    return {
        "start_ms": start_ms,
        "end_ms": end_ms,
        "records": records,
        "issues": issues,
    }


def _validated_record(entry: object, start_ms: int, end_ms: int) -> UsageRecord | None:
    if not isinstance(entry, dict):
        return None
    entry_id = entry.get("entry_id")
    provider = entry.get("provider")
    model = entry.get("model")
    api = entry.get("api")
    if not (
        _nonempty(entry_id)
        and _nonempty(provider)
        and _nonempty(model)
        and _nonempty(api)
    ):
        return None
    timestamp_ms = entry.get("timestamp_ms")
    if (
        not isinstance(timestamp_ms, int)
        or isinstance(timestamp_ms, bool)
        or timestamp_ms < start_ms
        or timestamp_ms >= end_ms
    ):
        return None
    tokens = entry.get("tokens")
    if not _is_token_int(tokens):
        return None
    estimated = entry.get("estimated_usd")
    if estimated is None:
        price = None
    elif _is_number(estimated) and estimated >= 0:
        price = float(estimated)
    else:
        return None
    return {
        "entry_id": entry_id,
        "timestamp_ms": timestamp_ms,
        "provider": provider,
        "model": model,
        "api": api,
        "tokens": tokens,
        "estimated_usd": price,
    }


def _validated_records(
    label: str, collection: object, start_ms: int, end_ms: int, issues: list[str]
) -> list[UsageRecord] | None:
    if not isinstance(collection, dict):
        issues.append(f"{label}: invalid collection, source ignored")
        return None
    if (
        collection.get("start_ms") != start_ms
        or collection.get("end_ms") != end_ms
        or not isinstance(collection.get("start_ms"), int)
        or not isinstance(collection.get("end_ms"), int)
    ):
        issues.append(f"{label}: window mismatch, source ignored")
        return None
    raw_records = collection.get("records")
    raw_issues = collection.get("issues")
    if not isinstance(raw_records, list) or not isinstance(raw_issues, list):
        issues.append(f"{label}: invalid collection, source ignored")
        return None
    if not all(isinstance(item, str) for item in raw_issues):
        issues.append(f"{label}: invalid collection, source ignored")
        return None
    records: list[UsageRecord] = []
    for entry in raw_records:
        record = _validated_record(entry, start_ms, end_ms)
        if record is None:
            issues.append(f"{label}: invalid usage record, source ignored")
            return None
        records.append(record)
    return records


def _provider_total(name: str, slot: dict | None) -> ProviderTotal:
    if slot is None:
        return {
            "provider": name,
            "tokens": 0,
            "estimated_usd": 0.0,
            "unpriced_records": 0,
            "unpriced_tokens": 0,
            "unpriced_estimated_usd": 0.0,
        }
    return {
        "provider": name,
        "tokens": slot["tokens"],
        "estimated_usd": math.fsum(slot["costs"]),
        "unpriced_records": slot["unpriced"],
        "unpriced_tokens": slot["unpriced_tokens"],
        "unpriced_estimated_usd": math.fsum(slot["unpriced_ests"]),
    }


def _bin_providers(
    merged: list[tuple[str, int, int, float | None, str]],
    order: list[str],
    bin_start: int,
    bin_end: int,
) -> list[ProviderTotal]:
    slots: dict[str, dict] = {}
    for provider, timestamp_ms, tokens, estimated, model in merged:
        if timestamp_ms < bin_start or timestamp_ms >= bin_end:
            continue
        display = _DISPLAY_PROVIDERS.get(provider, provider)
        slot = slots.setdefault(
            display,
            {"tokens": 0, "costs": [], "unpriced": 0, "unpriced_tokens": 0, "unpriced_ests": []},
        )
        slot["tokens"] += tokens
        if estimated is None:
            slot["unpriced"] += 1
            slot["unpriced_tokens"] += tokens
            slot["unpriced_ests"].append(tokens / 1_000_000 * _UNPRICED_USD_PER_MTOK.get(model, 0.0))
        else:
            slot["costs"].append(estimated)
    return [_provider_total(name, slots.get(name)) for name in order]


def _bin_sums(providers: list[ProviderTotal]) -> tuple[int, float, int]:
    return (
        sum(item["tokens"] for item in providers),
        math.fsum(item["estimated_usd"] for item in providers),
        sum(item["unpriced_records"] for item in providers),
    )


def merge_usage(
    collections: list[tuple[str, Collection]], start_ms: int, end_ms: int
) -> TokenSnapshot:
    issues: list[str] = []
    sources_ok: list[str] = []
    grouped: dict[tuple, list[UsageRecord]] = {}
    for label, collection in collections:
        records = _validated_records(label, collection, start_ms, end_ms, issues)
        if records is None:
            continue
        sources_ok.append(label)
        for item in collection["issues"]:
            issues.append(f"{label}: {item}")
        for record in records:
            key = (
                record["entry_id"],
                record["timestamp_ms"],
                record["provider"],
                record["model"],
                record["api"],
            )
            grouped.setdefault(key, []).append(record)
    token_conflicts = 0
    price_conflicts = 0
    merged: list[tuple[str, int, int, float | None, str]] = []
    for key in sorted(grouped):
        copies = grouped[key]
        token_values = {copy["tokens"] for copy in copies}
        if len(token_values) > 1:
            token_conflicts += 1
            continue
        tokens = next(iter(token_values))
        prices = {
            copy["estimated_usd"]
            for copy in copies
            if copy["estimated_usd"] is not None and copy["estimated_usd"] > 0
        }
        if len(prices) > 1:
            price_conflicts += 1
            continue
        if prices:
            estimated: float | None = next(iter(prices))
        elif tokens == 0 and any(
            copy["estimated_usd"] is not None for copy in copies
        ):
            estimated = 0.0
        else:
            estimated = None
        merged.append((key[2], key[1], tokens, estimated, key[3]))
    totals: dict[str, dict] = {}
    for provider, _timestamp_ms, tokens, estimated, model in merged:
        display = _DISPLAY_PROVIDERS.get(provider, provider)
        slot = totals.setdefault(
            display,
            {"tokens": 0, "costs": [], "unpriced": 0, "raw": set(), "unpriced_tokens": 0, "unpriced_ests": []},
        )
        slot["tokens"] += tokens
        slot["raw"].add(provider)
        if estimated is None:
            slot["unpriced"] += 1
            slot["unpriced_tokens"] += tokens
            slot["unpriced_ests"].append(tokens / 1_000_000 * _UNPRICED_USD_PER_MTOK.get(model, 0.0))
        else:
            slot["costs"].append(estimated)
    providers: list[ProviderTotal] = []
    order: list[str] = []
    for name in _BASELINE_PROVIDERS:
        providers.append(_provider_total(name, totals.pop(name, None)))
        order.append(name)
    for name in sorted(totals, key=lambda item: min(totals[item]["raw"])):
        providers.append(_provider_total(name, totals[name]))
        order.append(name)
    day_count = max(1, -(-(end_ms - start_ms) // DAY_MS))
    days: list[DayTotal] = []
    for index in range(day_count):
        bin_start = start_ms + index * DAY_MS
        bin_end = min(bin_start + DAY_MS, end_ms)
        day_providers = _bin_providers(merged, order, bin_start, bin_end)
        tokens, estimated_usd, unpriced_records = _bin_sums(day_providers)
        days.append(
            {
                "start_ms": bin_start,
                "end_ms": bin_end,
                "providers": day_providers,
                "tokens": tokens,
                "estimated_usd": estimated_usd,
                "unpriced_records": unpriced_records,
            }
        )
    hour_end = (end_ms // HOUR_MS + 1) * HOUR_MS
    hour_start = hour_end - HOUR_BIN_COUNT * HOUR_MS
    hour_records = [item for item in merged if hour_start <= item[1] < hour_end]
    hours: list[HourTotal] = []
    for index in range(HOUR_BIN_COUNT):
        bin_start = hour_start + index * HOUR_MS
        bin_end = bin_start + HOUR_MS
        hour_providers = _bin_providers(hour_records, order, bin_start, bin_end)
        tokens, estimated_usd, unpriced_records = _bin_sums(hour_providers)
        hours.append(
            {
                "start_ms": bin_start,
                "end_ms": bin_end,
                "providers": hour_providers,
                "tokens": tokens,
                "estimated_usd": estimated_usd,
                "unpriced_records": unpriced_records,
            }
        )
    if token_conflicts:
        issues.append(
            f"excluded {_count_phrase(token_conflicts, 'disputed identity', 'disputed identities')} with conflicting tokens"
        )
    if price_conflicts:
        issues.append(
            f"excluded {_count_phrase(price_conflicts, 'disputed identity', 'disputed identities')} with conflicting prices"
        )
    return {
        "start_ms": start_ms,
        "end_ms": end_ms,
        "providers": providers,
        "days": days,
        "hours": hours,
        "sources_ok": sources_ok,
        "issues": issues,
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--start-ms", required=True, type=int)
    parser.add_argument("--end-ms", required=True, type=int)
    parser.add_argument("--root", default=str(Path.home() / ".omp"))
    args = parser.parse_args(argv)
    if args.start_ms < 0 or args.end_ms < 0 or args.start_ms >= args.end_ms:
        parser.error("invalid time window")
    collection = collect_usage(
        Path(args.root).expanduser(), args.start_ms, args.end_ms
    )
    print(json.dumps(collection))
    return 2 if collection["issues"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
