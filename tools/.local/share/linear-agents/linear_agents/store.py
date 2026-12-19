import sqlite3
import threading
from collections.abc import Collection, Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS jobs (
    id INTEGER PRIMARY KEY,
    kind TEXT NOT NULL,
    session_id TEXT NOT NULL,
    activity_id TEXT,
    eligible TEXT,
    box TEXT,
    created_at REAL NOT NULL,
    routed_at REAL,
    claimed_at REAL,
    acked_at REAL
);
CREATE INDEX IF NOT EXISTS jobs_session ON jobs(session_id);
CREATE INDEX IF NOT EXISTS jobs_open ON jobs(routed_at) WHERE claimed_at IS NULL AND acked_at IS NULL;
CREATE INDEX IF NOT EXISTS jobs_activity ON jobs(activity_id) WHERE activity_id IS NOT NULL;
DELETE FROM jobs WHERE kind = 'created' AND activity_id IS NULL
    AND claimed_at IS NULL AND acked_at IS NULL
    AND EXISTS (
        SELECT 1 FROM jobs AS other
        WHERE other.kind = 'created' AND other.session_id = jobs.session_id
            AND (other.id < jobs.id OR other.claimed_at IS NOT NULL OR other.acked_at IS NOT NULL)
    );
CREATE TABLE IF NOT EXISTS sessions (
    session_id TEXT PRIMARY KEY,
    box TEXT NOT NULL,
    created_at REAL NOT NULL,
    closed INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS session_issues (
    session_id TEXT PRIMARY KEY,
    issue_id TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS session_issues_issue ON session_issues(issue_id);
DROP TABLE IF EXISTS webhooks_seen;
CREATE TABLE IF NOT EXISTS heartbeats (
    box TEXT PRIMARY KEY,
    at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS outages (
    box TEXT PRIMARY KEY,
    notified INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS refused (
    session_id TEXT PRIMARY KEY,
    reason TEXT NOT NULL,
    at REAL NOT NULL
);
"""

CLAIM_SQL = """
UPDATE jobs SET box = :box, claimed_at = :now
WHERE id = (
    SELECT id FROM jobs
    WHERE routed_at IS NOT NULL AND claimed_at IS NULL AND acked_at IS NULL
        AND (kind <> 'created' OR :allow_created = 1)
        AND instr(',' || eligible || ',', ',' || :box || ',') > 0
        AND (instr(eligible || ',', :box || ',') = 1 OR :now - routed_at >= :delay)
    ORDER BY id
    LIMIT 1
)
RETURNING id, kind, session_id, activity_id, eligible
"""

FALLBACK_SQL = """
SELECT MIN(routed_at) FROM jobs
WHERE routed_at IS NOT NULL AND claimed_at IS NULL AND acked_at IS NULL
    AND (kind <> 'created' OR :allow_created = 1)
    AND instr(',' || eligible || ',', ',' || :box || ',') > 0
    AND instr(eligible || ',', :box || ',') <> 1
    AND routed_at + :delay > :now
"""


@dataclass(frozen=True)
class Job:
    id: int
    kind: str
    session_id: str
    activity_id: str | None
    eligible: tuple[str, ...]


class _Local(threading.local):
    conn: sqlite3.Connection | None = None


def _job(row: tuple[int, str, str, str | None, str | None]) -> Job:
    job_id, kind, session_id, activity_id, eligible = row
    boxes = () if eligible is None else tuple(eligible.split(","))
    return Job(job_id, kind, session_id, activity_id, boxes)


class HubStore:
    def __init__(self, path: Path) -> None:
        self._path = path
        self._local = _Local()
        self._conn().executescript(SCHEMA)

    def _conn(self) -> sqlite3.Connection:
        conn = self._local.conn
        if conn is None:
            conn = sqlite3.connect(self._path, timeout=5, isolation_level=None)
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute("PRAGMA synchronous=NORMAL")
            self._local.conn = conn
        return conn

    @contextmanager
    def _tx(self) -> Iterator[sqlite3.Connection]:
        conn = self._conn()
        conn.execute("BEGIN IMMEDIATE")
        try:
            yield conn
        except BaseException:
            conn.execute("ROLLBACK")
            raise
        conn.execute("COMMIT")

    def enqueue(
        self,
        kind: str,
        session_id: str,
        activity_id: str | None,
        now: float,
    ) -> bool:
        with self._tx() as conn:
            if kind == "created":
                row = conn.execute(
                    "SELECT 1 FROM jobs WHERE kind = 'created' AND session_id = ?"
                    " UNION ALL SELECT 1 FROM sessions WHERE session_id = ? LIMIT 1",
                    (session_id, session_id),
                ).fetchone()
            elif activity_id is not None:
                row = conn.execute(
                    "SELECT 1 FROM jobs WHERE activity_id = ? LIMIT 1", (activity_id,)
                ).fetchone()
            else:
                row = None
            if row is not None:
                return False
            conn.execute(
                "INSERT INTO jobs(kind, session_id, activity_id, created_at) VALUES (?, ?, ?, ?)",
                (kind, session_id, activity_id, now),
            )
        return True

    def unrouted_jobs(self) -> list[Job]:
        rows = self._conn().execute(
            "SELECT id, kind, session_id, activity_id, eligible FROM jobs"
            " WHERE routed_at IS NULL ORDER BY id"
        ).fetchall()
        return [_job(row) for row in rows]

    def route_job(
        self, job_id: int, eligible: Sequence[str], now: float, issue_id: str | None = None
    ) -> None:
        with self._tx() as conn:
            conn.execute(
                "UPDATE jobs SET eligible = ?, routed_at = ? WHERE id = ?",
                (",".join(eligible), now, job_id),
            )
            if issue_id is not None:
                conn.execute(
                    "INSERT INTO session_issues(session_id, issue_id)"
                    " VALUES ((SELECT session_id FROM jobs WHERE id = ?), ?)"
                    " ON CONFLICT(session_id) DO UPDATE SET issue_id = excluded.issue_id",
                    (job_id, issue_id),
                )

    def drop_job(self, job_id: int) -> None:
        self._conn().execute("DELETE FROM jobs WHERE id = ?", (job_id,))

    def claim(self, box: str, allow_created: bool, now: float, delay_s: float) -> Job | None:
        params = {"box": box, "allow_created": int(allow_created), "now": now, "delay": delay_s}
        with self._tx() as conn:
            row = conn.execute(CLAIM_SQL, params).fetchone()
            if row is None:
                return None
            job = _job(row)
            if job.kind == "created":
                conn.execute(
                    "INSERT INTO sessions(session_id, box, created_at, closed) VALUES (?, ?, ?, 0)"
                    " ON CONFLICT(session_id) DO NOTHING",
                    (job.session_id, box, now),
                )
            elif job.kind == "prompted":
                conn.execute(
                    "INSERT INTO sessions(session_id, box, created_at, closed) VALUES (?, ?, ?, 0)"
                    " ON CONFLICT(session_id) DO UPDATE SET box = excluded.box, closed = 0",
                    (job.session_id, box, now),
                )
        return job

    def next_fallback_at(
        self, box: str, allow_created: bool, now: float, delay_s: float
    ) -> float | None:
        params = {"box": box, "allow_created": int(allow_created), "now": now, "delay": delay_s}
        row = self._conn().execute(FALLBACK_SQL, params).fetchone()
        earliest: float | None = row[0]
        return None if earliest is None else earliest + delay_s

    def claimed_box(self, job_id: int) -> str | None:
        row = self._conn().execute(
            "SELECT box FROM jobs WHERE id = ? AND claimed_at IS NOT NULL",
            (job_id,),
        ).fetchone()
        box: str | None = None if row is None else row[0]
        return box

    def ack(self, job_id: int, box: str, now: float) -> bool:
        cursor = self._conn().execute(
            "UPDATE jobs SET acked_at = COALESCE(acked_at, ?) WHERE id = ? AND box = ?"
            " AND claimed_at IS NOT NULL",
            (now, job_id, box),
        )
        return cursor.rowcount == 1

    def release_stale(self, now: float, timeout_s: float) -> int:
        with self._tx() as conn:
            stale = conn.execute(
                "SELECT id, kind, session_id, box FROM jobs"
                " WHERE claimed_at IS NOT NULL AND acked_at IS NULL AND claimed_at <= ?",
                (now - timeout_s,),
            ).fetchall()
            for job_id, kind, session_id, box in stale:
                if kind == "created":
                    conn.execute(
                        "DELETE FROM sessions WHERE session_id = ? AND box = ?",
                        (session_id, box),
                    )
                conn.execute(
                    "UPDATE jobs SET box = NULL, claimed_at = NULL WHERE id = ?", (job_id,)
                )
        return len(stale)

    def has_unacked_job(self, session_id: str) -> bool:
        row = self._conn().execute(
            "SELECT 1 FROM jobs WHERE session_id = ? AND acked_at IS NULL LIMIT 1",
            (session_id,),
        ).fetchone()
        return row is not None

    def has_blocking_job(self, job_id: int, session_id: str) -> bool:
        row = self._conn().execute(
            "SELECT 1 FROM jobs WHERE session_id = ? AND id <> ? AND acked_at IS NULL"
            " AND NOT (kind = 'prompted' AND routed_at IS NULL) LIMIT 1",
            (session_id, job_id),
        ).fetchone()
        return row is not None

    def session_box(self, session_id: str) -> str | None:
        row = self._conn().execute(
            "SELECT box FROM sessions WHERE session_id = ?", (session_id,)
        ).fetchone()
        box: str | None = None if row is None else row[0]
        return box

    def sticky_boxes(self, issue_id: str) -> list[str]:
        rows = self._conn().execute(
            "SELECT sessions.box FROM sessions"
            " JOIN session_issues ON session_issues.session_id = sessions.session_id"
            " WHERE session_issues.issue_id = ? AND sessions.closed = 0"
            " ORDER BY sessions.created_at DESC",
            (issue_id,),
        ).fetchall()
        return [row[0] for row in rows]

    def forget_session(self, session_id: str) -> None:
        self._conn().execute("DELETE FROM sessions WHERE session_id = ?", (session_id,))

    def open_sessions(self, box: str) -> list[str]:
        rows = self._conn().execute(
            "SELECT session_id FROM sessions WHERE box = ? AND closed = 0 ORDER BY created_at",
            (box,),
        ).fetchall()
        return [row[0] for row in rows]

    def close_session(self, session_id: str) -> None:
        self._conn().execute("UPDATE sessions SET closed = 1 WHERE session_id = ?", (session_id,))

    def heartbeat(self, box: str, now: float) -> None:
        self._conn().execute(
            "INSERT INTO heartbeats(box, at) VALUES (?, ?)"
            " ON CONFLICT(box) DO UPDATE SET at = excluded.at",
            (box, now),
        )

    def last_heartbeats(self) -> dict[str, float]:
        rows = self._conn().execute("SELECT box, at FROM heartbeats").fetchall()
        return {box: at for box, at in rows}

    def sync_outages(self, offline: Collection[str]) -> None:
        with self._tx() as conn:
            for box in offline:
                conn.execute("INSERT OR IGNORE INTO outages(box, notified) VALUES (?, 0)", (box,))
            for (box,) in conn.execute("SELECT box FROM outages").fetchall():
                if box not in offline:
                    conn.execute("DELETE FROM outages WHERE box = ?", (box,))

    def pending_outages(self) -> list[str]:
        rows = self._conn().execute(
            "SELECT box FROM outages WHERE notified = 0 ORDER BY box"
        ).fetchall()
        return [row[0] for row in rows]

    def mark_notified(self, box: str) -> None:
        self._conn().execute("UPDATE outages SET notified = 1 WHERE box = ?", (box,))

    def refuse(self, session_id: str, reason: str, now: float) -> None:
        self._conn().execute(
            "INSERT OR REPLACE INTO refused(session_id, reason, at) VALUES (?, ?, ?)",
            (session_id, reason, now),
        )

    def is_refused(self, session_id: str) -> bool:
        row = self._conn().execute(
            "SELECT 1 FROM refused WHERE session_id = ?", (session_id,)
        ).fetchone()
        return row is not None

    def adopt_prompted(self, job_id: int, session_id: str) -> None:
        with self._tx() as conn:
            conn.execute("DELETE FROM refused WHERE session_id = ?", (session_id,))
            conn.execute("UPDATE jobs SET kind = 'created' WHERE id = ? AND kind = 'prompted'", (job_id,))

    def prune(self, cutoff: float) -> None:
        with self._tx() as conn:
            conn.execute("DELETE FROM jobs WHERE acked_at IS NOT NULL AND acked_at < ?", (cutoff,))
