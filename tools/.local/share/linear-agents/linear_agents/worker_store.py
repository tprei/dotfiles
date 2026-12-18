from __future__ import annotations

import json
import sqlite3
import threading
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

PHASES = ("starting", "planning", "implementing", "review", "closed")
OPEN_PHASES = ("planning", "implementing", "review")
CAPACITY_PHASES = ("starting", "planning", "implementing")

_SCHEMA = """
CREATE TABLE IF NOT EXISTS tickets (
    identifier TEXT PRIMARY KEY,
    issue_id TEXT NOT NULL,
    team_id TEXT NOT NULL,
    session_id TEXT NOT NULL UNIQUE,
    project TEXT NOT NULL,
    phase TEXT NOT NULL CHECK (phase IN ('starting', 'planning', 'implementing', 'review', 'closed')),
    session_uuid TEXT NOT NULL,
    tern_block TEXT,
    branches TEXT NOT NULL,
    offload_repos TEXT NOT NULL,
    log_offset INTEGER NOT NULL DEFAULT 0,
    pr_urls TEXT NOT NULL DEFAULT '[]',
    last_output_mtime INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS inbox (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id TEXT NOT NULL UNIQUE,
    session_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    activity_id TEXT,
    acked INTEGER NOT NULL DEFAULT 0,
    done INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS seen_activities (
    activity_id TEXT PRIMARY KEY
);
"""

_TICKET_COLUMNS = (
    "identifier, issue_id, team_id, session_id, project, phase, session_uuid, tern_block, "
    "branches, offload_repos, log_offset, pr_urls, last_output_mtime"
)


@dataclass(frozen=True)
class Job:
    job_id: str
    session_id: str
    kind: str
    activity_id: str | None


@dataclass(frozen=True)
class Ticket:
    identifier: str
    issue_id: str
    team_id: str
    session_id: str
    project: str
    phase: str
    session_uuid: str
    tern_block: str | None
    branches: Mapping[str, str]
    offload_repos: tuple[str, ...]
    log_offset: int
    pr_urls: tuple[str, ...]
    last_output_mtime: int


class Store:
    def __init__(self, path: Path) -> None:
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._lock = threading.RLock()
        with self._lock:
            self._db.execute("PRAGMA journal_mode=WAL")
            self._db.executescript(_SCHEMA)

    def close(self) -> None:
        with self._lock:
            self._db.close()

    def enqueue(self, job: Job, *, acked: bool) -> bool:
        with self._lock, self._db:
            if job.activity_id is not None and self.seen(job.activity_id):
                return False
            inserted = self._db.execute(
                "INSERT OR IGNORE INTO inbox (job_id, session_id, kind, activity_id, acked) VALUES (?, ?, ?, ?, ?)",
                (job.job_id, job.session_id, job.kind, job.activity_id, int(acked)),
            )
        return inserted.rowcount > 0

    def staged(self) -> list[Job]:
        with self._lock:
            rows = self._db.execute(
                "SELECT job_id, session_id, kind, activity_id FROM inbox WHERE acked = 0 AND done = 0 ORDER BY seq"
            ).fetchall()
        return [Job(row["job_id"], row["session_id"], row["kind"], row["activity_id"]) for row in rows]

    def mark_acked(self, job_id: str) -> None:
        with self._lock, self._db:
            self._db.execute("UPDATE inbox SET acked = 1 WHERE job_id = ?", (job_id,))

    def drop(self, job_id: str) -> None:
        with self._lock, self._db:
            self._db.execute("DELETE FROM inbox WHERE job_id = ? AND acked = 0", (job_id,))

    def seen(self, activity_id: str) -> bool:
        with self._lock:
            return self._db.execute("SELECT 1 FROM seen_activities WHERE activity_id = ?", (activity_id,)).fetchone() is not None

    def seed_seen(self, activity_ids: Sequence[str]) -> None:
        with self._lock, self._db:
            self._db.executemany(
                "INSERT OR IGNORE INTO seen_activities (activity_id) VALUES (?)", [(item,) for item in activity_ids]
            )

    def next_job(self, session_id: str) -> Job | None:
        with self._lock:
            row = self._db.execute(
                "SELECT job_id, session_id, kind, activity_id FROM inbox "
                "WHERE session_id = ? AND done = 0 AND acked = 1 ORDER BY seq LIMIT 1",
                (session_id,),
            ).fetchone()
        if row is None:
            return None
        return Job(row["job_id"], row["session_id"], row["kind"], row["activity_id"])

    def finish(self, job: Job, *, reserve: bool) -> None:
        with self._lock, self._db:
            self._db.execute("UPDATE inbox SET done = 1 WHERE job_id = ?", (job.job_id,))
            if reserve and job.activity_id is not None:
                self._db.execute("INSERT OR IGNORE INTO seen_activities (activity_id) VALUES (?)", (job.activity_id,))

    def pending_sessions(self) -> list[str]:
        with self._lock:
            rows = self._db.execute(
                "SELECT DISTINCT session_id FROM inbox WHERE done = 0 AND acked = 1 ORDER BY seq"
            ).fetchall()
        return [row["session_id"] for row in rows]

    def active_count(self) -> int:
        placeholders = ", ".join("?" for _ in CAPACITY_PHASES)
        with self._lock:
            row = self._db.execute(
                f"SELECT (SELECT COUNT(*) FROM tickets WHERE phase IN ({placeholders})) "
                "+ (SELECT COUNT(*) FROM inbox WHERE kind = 'created' AND done = 0 "
                "AND session_id NOT IN (SELECT session_id FROM tickets)) AS total",
                CAPACITY_PHASES,
            ).fetchone()
        return int(row["total"])

    def ticket(self, identifier: str) -> Ticket | None:
        with self._lock:
            row = self._db.execute(f"SELECT {_TICKET_COLUMNS} FROM tickets WHERE identifier = ?", (identifier,)).fetchone()
        return None if row is None else _ticket(row)

    def ticket_for_session(self, session_id: str) -> Ticket | None:
        with self._lock:
            row = self._db.execute(f"SELECT {_TICKET_COLUMNS} FROM tickets WHERE session_id = ?", (session_id,)).fetchone()
        return None if row is None else _ticket(row)

    def open_tickets(self) -> list[Ticket]:
        placeholders = ", ".join("?" for _ in OPEN_PHASES)
        with self._lock:
            rows = self._db.execute(
                f"SELECT {_TICKET_COLUMNS} FROM tickets WHERE phase IN ({placeholders}) ORDER BY identifier",
                OPEN_PHASES,
            ).fetchall()
        return [_ticket(row) for row in rows]

    def put_ticket(self, ticket: Ticket) -> None:
        with self._lock, self._db:
            self._write_ticket(ticket)

    def claim_issue(self, ticket: Ticket) -> Ticket | None:
        with self._lock, self._db:
            self._db.execute("BEGIN IMMEDIATE")
            row = self._db.execute(
                f"SELECT {_TICKET_COLUMNS} FROM tickets WHERE identifier = ?", (ticket.identifier,)
            ).fetchone()
            if row is None or row["phase"] == "closed":
                self._write_ticket(ticket)
                return ticket
            return _ticket(row) if row["session_id"] == ticket.session_id else None

    def take_over(self, identifier: str, from_session_id: str, to_session_id: str) -> Ticket | None:
        placeholders = ", ".join("?" for _ in OPEN_PHASES)
        with self._lock, self._db:
            moved = self._db.execute(
                "UPDATE tickets SET session_id = ?, "
                "phase = CASE WHEN phase = 'review' THEN 'implementing' ELSE phase END "
                f"WHERE identifier = ? AND session_id = ? AND phase IN ({placeholders})",
                (to_session_id, identifier, from_session_id, *OPEN_PHASES),
            ).rowcount
            if moved != 1:
                return None
            row = self._db.execute(f"SELECT {_TICKET_COLUMNS} FROM tickets WHERE identifier = ?", (identifier,)).fetchone()
        return _ticket(row)

    def _write_ticket(self, ticket: Ticket) -> None:
        self._db.execute(
            f"INSERT OR REPLACE INTO tickets ({_TICKET_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                ticket.identifier,
                ticket.issue_id,
                ticket.team_id,
                ticket.session_id,
                ticket.project,
                ticket.phase,
                ticket.session_uuid,
                ticket.tern_block,
                json.dumps(dict(ticket.branches)),
                json.dumps(list(ticket.offload_repos)),
                ticket.log_offset,
                json.dumps(list(ticket.pr_urls)),
                ticket.last_output_mtime,
            ),
        )

    def set_branches(self, identifier: str, branches: Mapping[str, str]) -> None:
        with self._lock, self._db:
            self._db.execute(
                "UPDATE tickets SET branches = ? WHERE identifier = ?",
                (json.dumps(dict(branches)), identifier),
            )

    def set_phase(self, identifier: str, phase: str) -> None:
        with self._lock, self._db:
            self._db.execute("UPDATE tickets SET phase = ? WHERE identifier = ?", (phase, identifier))

    def set_block(self, identifier: str, block: str) -> None:
        with self._lock, self._db:
            self._db.execute("UPDATE tickets SET tern_block = ? WHERE identifier = ?", (block, identifier))

    def set_feed(self, identifier: str, log_offset: int, last_output_mtime: int) -> None:
        with self._lock, self._db:
            self._db.execute(
                "UPDATE tickets SET log_offset = ?, last_output_mtime = ? WHERE identifier = ?",
                (log_offset, last_output_mtime, identifier),
            )

    def add_pr_urls(self, identifier: str, urls: Sequence[str]) -> None:
        with self._lock, self._db:
            row = self._db.execute("SELECT pr_urls FROM tickets WHERE identifier = ?", (identifier,)).fetchone()
            current = _strings(json.loads(row["pr_urls"]))
            merged = current + [url for url in urls if url not in current]
            self._db.execute("UPDATE tickets SET pr_urls = ? WHERE identifier = ?", (json.dumps(merged), identifier))


def _ticket(row: sqlite3.Row) -> Ticket:
    return Ticket(
        identifier=row["identifier"],
        issue_id=row["issue_id"],
        team_id=row["team_id"],
        session_id=row["session_id"],
        project=row["project"],
        phase=row["phase"],
        session_uuid=row["session_uuid"],
        tern_block=row["tern_block"],
        branches=_string_map(json.loads(row["branches"])),
        offload_repos=tuple(_strings(json.loads(row["offload_repos"]))),
        log_offset=row["log_offset"],
        pr_urls=tuple(_strings(json.loads(row["pr_urls"]))),
        last_output_mtime=row["last_output_mtime"],
    )


def _strings(value: object) -> list[str]:
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        raise ValueError("expected a JSON list of strings")
    return [item for item in value if isinstance(item, str)]


def _string_map(value: object) -> dict[str, str]:
    if not isinstance(value, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in value.items()):
        raise ValueError("expected a JSON object of strings")
    return {k: v for k, v in value.items() if isinstance(k, str) and isinstance(v, str)}
