import argparse
import hmac
import json
import logging
import os
import queue
import re
import sys
import threading
import time
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Protocol
from urllib.parse import parse_qs, urlsplit

from linear_agents import sdnotify
from linear_agents.config import (
    AgentsConfig,
    HubCredentials,
    load_config,
    load_hub_credentials,
)
from linear_agents.linear_api import LinearClient, LinearError
from linear_agents.store import HubStore, Job
from linear_agents.webhook import WebhookError, parse_session_event

MAX_BODY_BYTES = 256 * 1024
DEFAULT_WAIT_S = 25
MAX_WAIT_S = 30
TICK_S = 1.0
WATCHDOG_EVERY_S = 10.0
WATCHDOG_STALL_S = 300.0
VIEWER_RETRY_EVERY_S = 10.0
PUBLIC_TIMEOUT_S = 10.0
PUBLIC_MAX_CONCURRENT = 16
RELEASE_EVERY_S = 15.0
OFFLINE_EVERY_S = 60.0
OFFLINE_AFTER_S = 300.0
CATCH_UP_EVERY_S = 60.0
PRUNE_EVERY_S = 86_400.0
CLAIM_TIMEOUT_S = 60.0
RETENTION_S = 7 * 86_400.0
CATCH_UP_LIMIT = 50
CATCH_UP_STALE_MAX_AGE_S = 86_400.0
ROUTING_BUDGET_S = 30.0
RETRY_FIRST_S = 1.0
RETRY_MAX_S = 60.0
BOX_LABEL = "box:"
CLOSED_STATUSES = frozenset({"complete", "error", "stale"})
CATCH_UP_STATUSES = frozenset({"pending", "active"})
LOGGER = logging.getLogger(__name__)


class IssueInfo(Protocol):
    @property
    def id(self) -> str: ...

    @property
    def project_name(self) -> str | None: ...

    @property
    def labels(self) -> Sequence[str]: ...


class SessionInfo(Protocol):
    @property
    def app_user_id(self) -> str: ...

    @property
    def status(self) -> str: ...

    @property
    def issue(self) -> IssueInfo | None: ...


class SessionSummary(Protocol):
    @property
    def id(self) -> str: ...

    @property
    def status(self) -> str: ...

    @property
    def app_user_id(self) -> str: ...

    @property
    def created_at(self) -> float: ...


class HubLinear(Protocol):
    def fetch_session(self, session_id: str) -> SessionInfo: ...

    def viewer(self) -> tuple[str, str]: ...

    def list_sessions(self, limit: int) -> Sequence[SessionSummary]: ...

    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None: ...


class RoutingRefused(Exception):
    pass


@dataclass(frozen=True)
class Notice:
    session_id: str
    body: str


def _attempt(label: str, action: Callable[[], None]) -> None:
    try:
        action()
    except Exception:
        LOGGER.exception("%s failed", label)


class Hub:
    def __init__(
        self,
        config: AgentsConfig,
        credentials: HubCredentials,
        store: HubStore,
        linear: HubLinear,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._config = config
        self._credentials = credentials
        self._store = store
        self._linear = linear
        self._app_user_id: str | None = None
        self._last_tick = clock()
        self._clock = clock
        self._conditions = {box: threading.Condition() for box in config.boxes}
        self._notices: queue.SimpleQueue[Notice] = queue.SimpleQueue()
        self._wake = threading.Event()
        self._next_due = {
            "viewer": 0.0,
            "release": 0.0,
            "offline": 0.0,
            "catch_up": 0.0,
            "prune": 0.0,
        }
        self._retry: dict[int, tuple[float, float]] = {}

    def box_known(self, box: str) -> bool:
        return box in self._conditions

    def authorized(self, box: str, token: str | None) -> bool:
        expected = self._credentials.box_tokens.get(box)
        if expected is None or token is None:
            return False
        return hmac.compare_digest(expected.encode(), token.encode())

    def receive_webhook(self, body: bytes, signature: str | None) -> int:
        now = self._clock()
        try:
            event = parse_session_event(
                self._credentials.webhook_secret, signature, body, int(now * 1000)
            )
        except WebhookError as error:
            print(f"linear-agent-hub: webhook rejected: {error}", file=sys.stderr)
            return 400
        if event is None:
            LOGGER.info("webhook ignored: not an agent session created or prompted event")
            return 200
        if self._app_user_id is not None and event.app_user_id != self._app_user_id:
            LOGGER.info("webhook ignored: session %s belongs to another app", event.session_id)
            return 200
        queued = self._store.enqueue(
            event.job_kind, event.session_id, event.activity_id, now, event.webhook_id
        )
        LOGGER.info(
            "webhook %s for session %s: %s", event.job_kind, event.session_id, "queued" if queued else "duplicate"
        )
        if queued:
            self._wake.set()
        return 200

    def claimed_box(self, job_id: int) -> str | None:
        return self._store.claimed_box(job_id)

    def ack(self, job_id: int, box: str) -> bool:
        return self._store.ack(job_id, box, self._clock())

    def heartbeat(self, box: str) -> None:
        self._store.heartbeat(box, self._clock())

    def wait_for_job(self, box: str, allow_created: bool, wait_s: float) -> Job | None:
        condition = self._conditions[box]
        deadline = time.monotonic() + wait_s
        with condition:
            while True:
                now = self._clock()
                job = self._claim(box, allow_created, now)
                if job is not None:
                    return job
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return None
                condition.wait(self._next_wait(box, allow_created, now, remaining))

    def _next_wait(self, box: str, allow_created: bool, now: float, remaining: float) -> float:
        due = self._store.next_fallback_at(
            box, allow_created, now, self._config.fallback_delay_s
        )
        if due is None:
            return remaining
        return min(remaining, due - now)

    def _claim(self, box: str, allow_created: bool, now: float) -> Job | None:
        job = self._store.claim(box, allow_created, now, self._config.fallback_delay_s)
        if job is not None and job.kind == "created":
            self._notices.put(Notice(job.session_id, f"Starting on {box}"))
        return job

    def run(self) -> None:
        while True:
            self._wake.wait(TICK_S)
            self.tick()

    def watchdog(self) -> None:
        while True:
            if self.watchdog_alive():
                sdnotify.notify("WATCHDOG=1")
            time.sleep(WATCHDOG_EVERY_S)

    def watchdog_alive(self) -> bool:
        return self._clock() - self._last_tick < WATCHDOG_STALL_S

    def _resolve_app_user(self) -> None:
        self._app_user_id, _organization_id = self._linear.viewer()

    def tick(self) -> None:
        self._wake.clear()
        now = self._clock()
        if self._app_user_id is None and self._due("viewer", VIEWER_RETRY_EVERY_S, now):
            _attempt("resolving app user", self._resolve_app_user)
        if self._app_user_id is not None:
            self._route_unrouted()
            if self._due("catch_up", CATCH_UP_EVERY_S, now):
                _attempt("catch-up", partial(self._catch_up, now))
        self._post_notices()
        if self._due("release", RELEASE_EVERY_S, now):
            _attempt("releasing stale claims", partial(self._release, now))
        if self._due("offline", OFFLINE_EVERY_S, now):
            _attempt("offline check", partial(self._check_offline, now))
        if self._due("prune", PRUNE_EVERY_S, now):
            _attempt("pruning", partial(self._store.prune, now - RETENTION_S))
        self._last_tick = self._clock()

    def _due(self, name: str, every_s: float, now: float) -> bool:
        if now < self._next_due[name]:
            return False
        self._next_due[name] = now + every_s
        return True

    def _route_unrouted(self) -> None:
        started = self._clock()
        for job in self._store.unrouted_jobs():
            now = self._clock()
            if now - started >= ROUTING_BUDGET_S:
                return
            retry = self._retry.get(job.id)
            if retry is not None and now < retry[0]:
                continue
            _attempt(f"routing job {job.id}", partial(self._route_one, job, now))

    def _route_one(self, job: Job, now: float) -> None:
        try:
            self._route(job, now)
        except LinearError as error:
            self._route_failed(job, error, now)
        else:
            self._retry.pop(job.id, None)

    def _route_failed(self, job: Job, error: LinearError, now: float) -> None:
        if not error.retryable:
            LOGGER.warning("dropping job %d after Linear error: %s", job.id, error)
            self._retry.pop(job.id, None)
            self._store.drop_job(job.id)
            return
        previous = self._retry.get(job.id)
        delay = RETRY_FIRST_S if previous is None else min(previous[1] * 2, RETRY_MAX_S)
        self._retry[job.id] = (now + delay, delay)
        LOGGER.warning("routing job %d failed, retrying in %.0f s: %s", job.id, delay, error)

    def _route(self, job: Job, now: float) -> None:
        box = self._store.session_box(job.session_id)
        if box is not None and box not in self._config.boxes:
            if job.kind != "created":
                self._linear.create_activity(
                    job.session_id,
                    {
                        "type": "error",
                        "body": f"The box that ran this session ({box}) is no longer configured."
                        " Assign the issue to the agent again.",
                    },
                )
                self._store.drop_job(job.id)
                return
            self._store.forget_session(job.session_id)
            box = None
        if box is not None:
            self._store.route_job(job.id, (box,), now)
            self._wake_boxes((box,))
            return
        if job.kind == "stop":
            self._store.drop_job(job.id)
            return
        if job.kind == "prompted":
            if self._store.has_blocking_job(job.id, job.session_id):
                return
            self._store.adopt_prompted(job.id, job.session_id)
        session = self._linear.fetch_session(job.session_id)
        if session.app_user_id != self._app_user_id:
            self._store.refuse(job.session_id, "not ours", now)
            self._store.drop_job(job.id)
            return
        try:
            issue_id, eligible = self._eligible(session)
        except RoutingRefused as refusal:
            self._linear.create_activity(
                job.session_id, {"type": "elicitation", "body": str(refusal)}
            )
            self._store.refuse(job.session_id, str(refusal), now)
            self._store.drop_job(job.id)
            return
        self._linear.create_activity(
            job.session_id, {"type": "thought", "body": f"Queued for {', '.join(eligible)}"}
        )
        self._store.route_job(job.id, eligible, now, issue_id)
        self._wake_boxes(eligible)

    def _eligible(self, session: SessionInfo) -> tuple[str, tuple[str, ...]]:
        issue = session.issue
        project = (
            None
            if issue is None or issue.project_name is None
            else self._config.projects.get(issue.project_name)
        )
        if project is None or issue is None:
            names = ", ".join(self._config.projects)
            raise RoutingRefused(f"Which project is this for? Add it to one of: {names}.")
        pins = [label.removeprefix(BOX_LABEL) for label in issue.labels if label.startswith(BOX_LABEL)]
        if not pins:
            sticky = self._sticky_box(issue.id)
            if sticky is None:
                return issue.id, project.boxes
            return issue.id, (sticky,)
        if len(pins) == 1 and pins[0] in project.boxes:
            return issue.id, (pins[0],)
        boxes = ", ".join(project.boxes)
        raise RoutingRefused(
            f"Which box should run this? Add one label box:<name> for one of: {boxes}."
        )

    def _sticky_box(self, issue_id: str) -> str | None:
        for box in self._store.sticky_boxes(issue_id):
            if box in self._config.boxes:
                return box
        return None

    def _wake_boxes(self, boxes: Iterable[str]) -> None:
        for box in boxes:
            condition = self._conditions[box]
            with condition:
                condition.notify_all()

    def _post_notices(self) -> None:
        while not self._notices.empty():
            notice = self._notices.get_nowait()
            content = {"type": "thought", "body": notice.body}
            _attempt(
                f"posting to {notice.session_id}",
                partial(self._linear.create_activity, notice.session_id, content),
            )

    def _release(self, now: float) -> None:
        if self._store.release_stale(now, CLAIM_TIMEOUT_S):
            self._wake_boxes(self._conditions)

    def _check_offline(self, now: float) -> None:
        heartbeats = self._store.last_heartbeats()
        offline = {
            box
            for box in self._config.boxes
            if box in heartbeats and now - heartbeats[box] > OFFLINE_AFTER_S
        }
        self._store.sync_outages(offline)
        for box in self._store.pending_outages():
            self._announce_outage(box)

    def _announce_outage(self, box: str) -> None:
        for session_id in self._store.open_sessions(box):
            if self._linear.fetch_session(session_id).status in CLOSED_STATUSES:
                self._store.close_session(session_id)
                continue
            body = f"{box} is offline. This session continues when it is back."
            self._linear.create_activity(session_id, {"type": "thought", "body": body})
        self._store.mark_notified(box)

    def _catch_up(self, now: float) -> None:
        for summary in self._linear.list_sessions(CATCH_UP_LIMIT):
            if summary.app_user_id != self._app_user_id:
                continue
            recently_stale = summary.status == "stale" and now - summary.created_at <= CATCH_UP_STALE_MAX_AGE_S
            if summary.status not in CATCH_UP_STATUSES and not recently_stale:
                continue
            if self._store.session_box(summary.id) is not None:
                continue
            if self._store.is_refused(summary.id) or self._store.has_unacked_job(summary.id):
                continue
            self._store.enqueue("created", summary.id, None, now)


class _Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: object) -> None:
        pass

    def _send(self, status: int, body: bytes = b"", *, close: bool = False) -> None:
        self.send_response(status)
        if status != 204:
            self.send_header("Content-Length", str(len(body)))
        if close:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def _bearer(self) -> str | None:
        value = self.headers.get("Authorization", "")
        prefix = "Bearer "
        return value[len(prefix) :] if value.startswith(prefix) else None


def public_handler(hub: Hub) -> type[BaseHTTPRequestHandler]:
    slots = threading.BoundedSemaphore(PUBLIC_MAX_CONCURRENT)

    class PublicHandler(_Handler):
        timeout = PUBLIC_TIMEOUT_S

        def do_GET(self) -> None:
            self._admitted(partial(self._send, 404))

        def do_POST(self) -> None:
            self._admitted(self._webhook)

        def _admitted(self, serve: Callable[[], None]) -> None:
            if not slots.acquire(blocking=False):
                self._send(503, close=True)
                return
            try:
                serve()
            finally:
                slots.release()

        def _webhook(self) -> None:
            if urlsplit(self.path).path != "/linear/webhook":
                self._send(404, close=True)
                return
            length = self.headers.get("Content-Length", "")
            if not length.isdigit():
                self._send(400, close=True)
                return
            if int(length) > MAX_BODY_BYTES:
                self._send(413, close=True)
                return
            body = self.rfile.read(int(length))
            self._send(hub.receive_webhook(body, self.headers.get("Linear-Signature")))

    return PublicHandler


def private_handler(hub: Hub) -> type[BaseHTTPRequestHandler]:
    class PrivateHandler(_Handler):
        def do_GET(self) -> None:
            url = urlsplit(self.path)
            if url.path != "/jobs":
                self._send(404)
                return
            query = parse_qs(url.query)
            box = query.get("box", [""])[0]
            if not hub.box_known(box):
                self._send(404)
                return
            if not hub.authorized(box, self._bearer()):
                self._send(403)
                return
            try:
                wait_s = float(query.get("wait", [str(DEFAULT_WAIT_S)])[0])
            except ValueError:
                self._send(400)
                return
            allow_created = query.get("created", ["1"])[0] != "0"
            job = hub.wait_for_job(box, allow_created, min(max(wait_s, 0.0), MAX_WAIT_S))
            if job is None:
                self._send(204)
                return
            payload = {
                "id": job.id,
                "kind": job.kind,
                "eligible": list(job.eligible),
                "agent_session_id": job.session_id,
                "activity_id": job.activity_id,
            }
            self._send(200, json.dumps(payload).encode())

        def do_POST(self) -> None:
            url = urlsplit(self.path)
            query = parse_qs(url.query)
            if url.path == "/heartbeat":
                box = query.get("box", [""])[0]
                if not hub.box_known(box):
                    self._send(404, close=True)
                    return
                if not hub.authorized(box, self._bearer()):
                    self._send(403, close=True)
                    return
                hub.heartbeat(box)
                self._send(204, close=True)
                return
            match = re.fullmatch(r"/jobs/(\d+)/ack", url.path)
            if match is None:
                self._send(404, close=True)
                return
            job_id = int(match.group(1))
            claimed = hub.claimed_box(job_id)
            if claimed is None:
                self._send(404, close=True)
                return
            if not hub.authorized(claimed, self._bearer()):
                self._send(403, close=True)
                return
            self._send(200 if hub.ack(job_id, claimed) else 409, close=True)

    return PrivateHandler


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="linear-agent-hub")
    parser.add_argument("--config", type=Path, default=Path("/etc/linear-agents/projects.json"))
    credentials_dir = os.environ.get("CREDENTIALS_DIRECTORY", "/etc/linear-agents")
    parser.add_argument(
        "--credentials",
        type=Path,
        default=Path(credentials_dir) / "hub-credentials.json",
    )
    state_dir = os.environ.get("STATE_DIRECTORY", "/var/lib/linear-agents-hub")
    parser.add_argument("--state-dir", type=Path, default=Path(state_dir))
    parser.add_argument("--public-port", type=int, default=3390)
    parser.add_argument("--private-port", type=int, default=3391)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")
    args = _parser().parse_args(argv)
    config = load_config(args.config)
    credentials = load_hub_credentials(args.credentials)
    linear = LinearClient(
        client_id=credentials.client_id,
        client_secret=credentials.client_secret,
        state_dir=args.state_dir,
    )
    hub = Hub(
        config,
        credentials,
        HubStore(args.state_dir / "hub.db"),
        linear,
    )
    public = ThreadingHTTPServer(("127.0.0.1", args.public_port), public_handler(hub))
    private = ThreadingHTTPServer(("127.0.0.1", args.private_port), private_handler(hub))
    threading.Thread(target=hub.run, daemon=True).start()
    threading.Thread(target=hub.watchdog, daemon=True).start()
    threading.Thread(target=public.serve_forever, daemon=True).start()
    sdnotify.notify("READY=1")
    private.serve_forever()
    return 0
