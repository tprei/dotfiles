from __future__ import annotations

import argparse
import logging
import os
import re
import shlex
import shutil
import threading
import time
import uuid
from collections.abc import Callable, Iterator, Mapping, Sequence
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import contextmanager
from dataclasses import replace
from pathlib import Path
from typing import TYPE_CHECKING, Protocol, runtime_checkable

from linear_agents import prompts, render, sdnotify
from linear_agents.bridge import Bridge, OutputImage, TicketRef, TurnOutcome
from linear_agents.config import (
    AgentsConfig,
    BoxSpec,
    ProjectSpec,
    load_config,
    load_worker_credentials,
)
from linear_agents.linear_api import CLOSED_STATE_TYPES
from linear_agents.omp_log import LogEvent, decode_line
from linear_agents.worker_helper import (
    RESTORE_MISSING,
    Helper,
    HelperError,
    Output,
    Prepared,
    WatchLine,
    session_blocks,
)
from linear_agents.worker_hub import HubClient, HubError, HubJob, JobGone
from linear_agents.worker_store import OPEN_PHASES, Job, Store, Ticket

if TYPE_CHECKING:
    from linear_agents.linear_api import ActivityInfo, IssueInfo, SessionInfo

LANES = 4
RECONCILE_S = 300.0
HEARTBEAT_S = 60.0
WATCHDOG_S = 10.0
STALL_S = 300.0
POLL_WAIT_S = 25
SUSPEND_S = 10.0
WATCH_BACKOFF_MAX_S = 30.0
HUB_BACKOFF_MAX_S = 30.0
ACK_DEADLINE_S = 45.0
ACK_BACKOFF_MAX_S = 8.0
ATTACHMENT_MAX_BYTES = 25 * 1024 * 1024
ATTACHMENT_TOTAL_BYTES = 100 * 1024 * 1024
ATTACHMENT_MAX_FILES = 10
RECENT_LIMIT = 20
IN_PROGRESS = "In Progress"
DELEGATED_AGAIN = "The issue was delegated to you again. Continue with it."
BOX_LABEL = "box:"
ATTACHMENT = re.compile(r"!?\[([^\]\n]*)\]\((https://uploads\.linear\.app/[^)\s]+)\)")
DEFAULT_HELPER = "sudo -n -u agent /opt/linear-agents/bin/linear-agent-helper"
DEFAULT_CONFIG = Path("/etc/linear-agents/projects.json")
DEFAULT_HANDOFF = Path("/var/lib/linear-agents-in")
WHISPER_MODELS = Path("/opt/whisper.cpp/models")

log = logging.getLogger(__name__)


class WorkerError(Exception):
    """Startup or configuration failure."""


class JobFailed(Exception):
    """A job cannot succeed; the failure is reported to the session."""


class Rejected(Exception):
    def __init__(self, reason: str, *, post: bool) -> None:
        super().__init__(reason)
        self.reason = reason
        self.post = post


class ActivityUnverified(Rejected):
    pass


@runtime_checkable
class LinearFailure(Protocol):
    status: int
    retryable: bool
    body: str


class WorkerLinear(Protocol):
    def viewer(self) -> tuple[str, str]: ...

    def fetch_session(self, session_id: str) -> SessionInfo: ...

    def fetch_activity(self, activity_id: str) -> ActivityInfo: ...

    def recent_activities(self, session_id: str, limit: int) -> list[ActivityInfo]: ...

    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None: ...

    def set_issue_state(self, issue_id: str, team_id: str, state_name: str) -> None: ...

    def download(self, url: str, dest: Path, max_bytes: int) -> int: ...


class WatchControl(Protocol):
    def watch(self, ticket: str, session_uuid: str, offset: int) -> None: ...

    def unwatch(self, ticket: str) -> None: ...

    def close(self) -> None: ...


class WorkerHelper(Protocol):
    def prepare(self, ticket: str, project: str, slug: str) -> Prepared: ...

    def run(self, *args: str, stdin: str | None = None) -> str: ...

    def ls(self) -> str: ...

    def outputs(self, ticket: str, since_ns: int) -> list[Output]: ...

    def watch(self, on_line: Callable[[WatchLine], None], on_exit: Callable[[], None]) -> WatchControl: ...


class WorkerBridge(Protocol):
    def feed(
        self,
        ticket: TicketRef,
        events: Sequence[LogEvent],
        images: Callable[[], list[OutputImage]],
        known_prs: frozenset[str],
    ) -> TurnOutcome | None: ...

    def flush_due(self) -> None: ...


class HubPort(Protocol):
    def heartbeat(self) -> None: ...

    def poll(self, wait_s: int, created: bool) -> HubJob | None: ...

    def ack(self, job_id: int) -> None: ...


class Liveness:
    def __init__(self, clock: Callable[[], float]) -> None:
        self._clock = clock
        self._lock = threading.Lock()
        self._busy: dict[str, float] = {}

    @contextmanager
    def busy(self, loop: str) -> Iterator[None]:
        with self._lock:
            self._busy[loop] = self._clock()
        try:
            yield
        finally:
            with self._lock:
                self._busy.pop(loop, None)

    def healthy(self, limit_s: float) -> bool:
        now = self._clock()
        with self._lock:
            return all(now - since <= limit_s for since in self._busy.values())


class Worker:
    def __init__(
        self,
        *,
        box: BoxSpec,
        config: AgentsConfig,
        app_user_id: str,
        linear: WorkerLinear,
        bridge: WorkerBridge,
        store: Store,
        helper: WorkerHelper,
        handoff: Path,
        clock: Callable[[], float],
        notify: Callable[[str], None],
        sleep: Callable[[float], None] = time.sleep,
        lanes: int = LANES,
        suspend_s: float = SUSPEND_S,
    ) -> None:
        self._box = box
        self._projects = config.projects
        self._allowed = config.allowed_user_ids
        self._app_user_id = app_user_id
        self._linear = linear
        self._bridge = bridge
        self._store = store
        self._helper = helper
        self._handoff = handoff
        self._whisper = WHISPER_MODELS / box.whisper_model
        self._clock = clock
        self._notify = notify
        self._sleep = sleep
        self._suspend_s = suspend_s
        self._io = threading.RLock()
        self._lanes: dict[str, threading.RLock] = {}
        self._lanes_lock = threading.Lock()
        self._pool = ThreadPoolExecutor(max_workers=lanes) if lanes > 0 else None
        self._suspended: set[str] = set()
        self._reported: dict[str, str] = {}
        self._watcher: WatchControl | None = None
        self._watch_delay = 1.0
        self._closing = threading.Event()
        self._liveness = Liveness(clock)

    def start(self) -> None:
        with self._io:
            self._watcher = self._helper.watch(self._on_watch_line, self._on_watch_exit)
            for ticket in self._store.open_tickets():
                self._watch(ticket)
        threading.Thread(target=self._tick, name="tick", daemon=True).start()
        threading.Thread(target=self._watchdog, name="watchdog", daemon=True).start()
        self._notify("READY=1")

    def close(self) -> None:
        self._closing.set()
        if self._watcher is not None:
            self._watcher.close()
        if self._pool is not None:
            self._pool.shutdown(wait=False)

    def accept(self, hub: HubPort, job: HubJob) -> None:
        local = Job(str(job.id), job.agent_session_id, job.kind, job.activity_id)
        inserted = self._store.enqueue(local, acked=False)
        if self._settle(hub, local) and inserted:
            self.schedule(local.session_id)

    def _settle(self, hub: HubPort, job: Job) -> bool:
        if not self._ack(hub, int(job.job_id)):
            self._store.drop(job.job_id)
            return False
        self._store.mark_acked(job.job_id)
        return True

    def _settle_staged(self, hub: HubPort) -> None:
        for job in self._store.staged():
            if self._settle(hub, job):
                self.schedule(job.session_id)

    def schedule(self, session_id: str) -> None:
        self._submit(self.drain, session_id)

    def drain(self, session_id: str) -> None:
        with self._lane(session_id):
            while (job := self._store.next_job(session_id)) is not None:
                if job.kind != "created" and job.activity_id is not None and self._store.seen(job.activity_id):
                    self._store.finish(job, reserve=False)
                    continue
                verified = True
                try:
                    self._handle(job)
                except Rejected as rejection:
                    verified = not isinstance(rejection, ActivityUnverified)
                    log.info("%s: rejected %s job %s: %s", session_id, job.kind, job.job_id, rejection.reason)
                    if rejection.post:
                        self._post_quietly(job.session_id, {"type": "error", "body": f"Rejected: {rejection.reason}"})
                except Exception as error:
                    if not _is_failure(error):
                        raise
                    if _is_retryable(error):
                        log.warning("%s: %s job %s will retry: %s", session_id, job.kind, job.job_id, error)
                        return
                    self._post_quietly(job.session_id, {"type": "error", "body": f"Worker failed: {error}"})
                self._store.finish(job, reserve=verified and job.kind in ("prompted", "stop"))

    def reconcile(self) -> None:
        for session_id in self._store.pending_sessions():
            self.schedule(session_id)
        for ticket in self._store.open_tickets():
            self._submit(self._reconcile_ticket, ticket.identifier)

    def serve(self, hub: HubPort) -> None:
        next_beat = 0.0
        next_reconcile = self._clock()
        delay = 1.0
        with self._liveness.busy("poll"):
            self._settle_staged(hub)
        while not self._closing.is_set():
            with self._liveness.busy("poll"):
                try:
                    if self._clock() >= next_beat:
                        hub.heartbeat()
                        next_beat = self._clock() + HEARTBEAT_S
                    job = hub.poll(POLL_WAIT_S, created=self._store.active_count() < self._box.max_sessions)
                    if job is not None:
                        self.accept(hub, job)
                    delay = 1.0
                except HubError as error:
                    log.warning("hub: %s; retrying in %gs", error, delay)
                    self._sleep(delay)
                    delay = min(delay * 2, HUB_BACKOFF_MAX_S)
                if self._clock() >= next_reconcile:
                    next_reconcile = self._clock() + RECONCILE_S
                    self.reconcile()

    def _ack(self, hub: HubPort, job_id: int) -> bool:
        deadline = self._clock() + ACK_DEADLINE_S
        delay = 1.0
        while True:
            try:
                hub.ack(job_id)
                return True
            except JobGone:
                log.info("hub no longer has job %d; dropping it", job_id)
                return False
            except HubError as error:
                if self._clock() + delay > deadline:
                    log.warning("ack %d failed until the deadline; the hub will redeliver: %s", job_id, error)
                    return False
                log.warning("ack %d failed; retrying in %gs: %s", job_id, delay, error)
                self._sleep(delay)
                delay = min(delay * 2, ACK_BACKOFF_MAX_S)

    def _submit(self, work: Callable[[str], None], key: str) -> None:
        if self._pool is None:
            work(key)
            return
        self._pool.submit(work, key).add_done_callback(_report)

    def _reconcile_ticket(self, identifier: str) -> None:
        ticket = self._store.ticket(identifier)
        if ticket is None:
            return
        with self._lane(ticket.session_id):
            current = self._store.ticket(identifier)
            if current is None or current.session_id != ticket.session_id or current.phase not in OPEN_PHASES:
                return
            try:
                if self._closed_upstream(current):
                    return
                live = self._resume(current)
                if live is not None:
                    self._catch_up(live)
            except Exception as error:
                if not _is_failure(error):
                    raise
                self._reconcile_failed(current, error)
                return
            self._reported.pop(identifier, None)

    def _reconcile_failed(self, ticket: Ticket, error: Exception) -> None:
        log.warning("%s: reconcile failed: %s", ticket.identifier, error)
        message = str(error)
        if _is_retryable(error) or self._reported.get(ticket.identifier) == message:
            return
        self._reported[ticket.identifier] = message
        self._post_quietly(ticket.session_id, {"type": "error", "body": f"Worker check failed on {self._box.name}: {message}"})

    def _handle(self, job: Job) -> None:
        if job.kind == "created":
            self._created(job)
        elif job.kind == "prompted":
            self._prompted(job)
        elif job.kind == "stop":
            self._stopped(job)
        else:
            raise JobFailed(f"unknown job kind {job.kind}")

    def _created(self, job: Job) -> None:
        existing = self._store.ticket_for_session(job.session_id)
        if existing is not None and existing.phase != "starting":
            self._watch(existing)
            return
        with self._io:
            session = self._linear.fetch_session(job.session_id)
        issue, project = self._vet_session(session)
        starting = Ticket(
            identifier=issue.identifier,
            issue_id=issue.id,
            team_id=issue.team_id,
            session_id=job.session_id,
            project=project.name,
            phase="starting",
            session_uuid=str(uuid.uuid4()),
            tern_block=None,
            branches={},
            offload_repos=tuple(repo.key for repo in project.repos if repo.offload),
            log_offset=0,
            pr_urls=(),
            last_output_mtime=0,
        )
        claimed = self._store.claim_issue(starting)
        if claimed is None:
            held = self._store.ticket(issue.identifier)
            if held is not None and held.phase in OPEN_PHASES and self._take_over(job, session, issue, held):
                return
            self._post(
                job.session_id,
                {
                    "type": "elicitation",
                    "body": f"This issue already has a running session on {self._box.name}; reply in that thread.",
                },
            )
            return
        try:
            ticket = self._launch(session, issue, project, claimed)
        except Exception as error:
            if _is_failure(error) and not _is_retryable(error):
                self._discard(issue.identifier, project.name)
            raise
        self._watch(ticket)
        self._in_progress(ticket)

    def _launch(
        self,
        session: SessionInfo,
        issue: IssueInfo,
        project: ProjectSpec,
        claimed: Ticket,
    ) -> Ticket:
        prepared = self._helper.prepare(issue.identifier, project.name, _slug(issue.title))
        self._store.set_branches(claimed.identifier, prepared.branches)
        ticket = replace(claimed, branches=dict(prepared.branches))
        with self._io:
            activities = self._linear.recent_activities(claimed.session_id, RECENT_LIMIT)
        self._store.seed_seen(_delegation_prompt(activities))
        files, transcripts = self._attachments(
            issue.identifier, [issue.description or "", session.source_comment_body or ""], "source"
        )
        prompt = prompts.planning(
            f"{issue.identifier}: {issue.title}",
            issue.description,
            session.source_comment_body,
            _repo_map(project, prepared),
            files,
            transcripts,
            project.name,
        )
        (self._handoff / issue.identifier / "prompt.md").write_text(prompt + "\n", encoding="utf-8")
        running = self._start(ticket)
        self._store.set_phase(ticket.identifier, "planning")
        return replace(running, phase="planning")

    def _discard(self, identifier: str, project: str) -> None:
        try:
            self._helper.run("cleanup", identifier, project)
        except HelperError as error:
            log.warning("%s: cleanup after a failed start: %s", identifier, error)
        folder = self._handoff / identifier
        if folder.exists():
            shutil.rmtree(folder)
        self._store.set_phase(identifier, "closed")

    def _take_over(self, job: Job, session: SessionInfo, issue: IssueInfo, held: Ticket) -> bool:
        with self._io:
            activities = self._linear.recent_activities(job.session_id, RECENT_LIMIT)
        body = session.source_comment_body or DELEGATED_AGAIN
        files, transcripts = self._attachments(issue.identifier, [body], job.session_id)
        with self._lane(held.session_id):
            ticket = self._store.take_over(held.identifier, held.session_id, job.session_id)
        if ticket is None:
            return False
        self._store.seed_seen(_delegation_prompt(activities))
        self._watch(ticket)
        self._deliver(ticket, body, files, transcripts)
        return True

    def _prompted(self, job: Job) -> None:
        activity = self._vet_activity(job)
        ticket = self._store.ticket_for_session(job.session_id)
        if activity.signal == "stop":
            self._stop(job.session_id, ticket)
            return
        if activity.kind != "prompt":
            raise Rejected("not a user reply", post=False)
        if ticket is None or ticket.phase not in OPEN_PHASES:
            raise Rejected(
                f"this session has no running agent on {self._box.name}; assign the issue to the agent again to start one",
                post=True,
            )
        body = activity.body or ""
        files, transcripts = self._attachments(ticket.identifier, [body], activity.id)
        self._deliver(ticket, body, files, transcripts)

    def _deliver(self, ticket: Ticket, body: str, files: Sequence[Path], transcripts: Sequence[tuple[str, str]]) -> None:
        live = self._resume(ticket)
        if live is None:
            return
        if live.phase == "planning" and body.strip().lower() == "go":
            self._send(live, prompts.approved(live.branches, live.offload_repos))
            self._store.set_phase(live.identifier, "implementing")
        else:
            self._send(live, prompts.reply(body, files, transcripts))
        self._in_progress(live)

    def _stopped(self, job: Job) -> None:
        activity = self._vet_activity(job)
        if activity.signal != "stop":
            raise ActivityUnverified("the activity is not a stop signal", post=False)
        self._stop(job.session_id, self._store.ticket_for_session(job.session_id))

    def _stop(self, session_id: str, ticket: Ticket | None) -> None:
        if ticket is None or ticket.tern_block is None or ticket.phase not in OPEN_PHASES or not self._is_live(ticket):
            raise Rejected("no running session for this ticket", post=False)
        self._helper.run("stop", ticket.identifier, ticket.tern_block)
        self._post(session_id, {"type": "response", "body": "Stopped. Reply to continue."})

    def _vet_session(self, session: SessionInfo) -> tuple[IssueInfo, ProjectSpec]:
        if session.app_user_id != self._app_user_id:
            raise Rejected("session belongs to another app user", post=False)
        if session.creator_id is None or session.creator_id not in self._allowed:
            raise Rejected("the session creator is not allowed", post=True)
        issue = session.issue
        if issue is None:
            raise Rejected("the session has no issue", post=True)
        if session.issue_creator_id is None or session.issue_creator_id not in self._allowed:
            raise Rejected("the issue was created by someone who is not allowed", post=True)
        if any(editor not in self._allowed for editor in session.description_editor_ids):
            raise Rejected("the description was edited by someone who is not allowed", post=True)
        if not session.description_edits_attributed:
            raise Rejected("the description has an edit that cannot be attributed to an allowed user", post=True)
        if session.source_comment_body is not None and (
            session.source_comment_author_id is None or session.source_comment_author_id not in self._allowed
        ):
            raise Rejected("the comment that started this session is not from an allowed user", post=True)
        project = None if issue.project_name is None else self._projects.get(issue.project_name)
        if project is None:
            raise Rejected(f"project {issue.project_name} is not configured", post=True)
        if self._box.name not in project.boxes:
            raise Rejected(f"project {project.name} does not run on {self._box.name}", post=True)
        pins = [label.removeprefix(BOX_LABEL) for label in issue.labels if label.startswith(BOX_LABEL)]
        if pins and pins != [self._box.name]:
            raise Rejected(f"the issue is pinned to {', '.join(pins)}, not {self._box.name}", post=True)
        return issue, project

    def _vet_activity(self, job: Job) -> ActivityInfo:
        if job.activity_id is None:
            raise JobFailed("the job has no activity")
        with self._io:
            activity = self._linear.fetch_activity(job.activity_id)
        if activity.session_id != job.session_id:
            raise ActivityUnverified("the activity belongs to another session", post=False)
        if activity.prompt_author_id is None or activity.prompt_author_id not in self._allowed:
            raise ActivityUnverified("the activity author is not allowed", post=False)
        return activity

    def _start(self, ticket: Ticket) -> Ticket:
        if self._is_live(ticket):
            return ticket
        args = (ticket.identifier, ticket.project, ticket.session_uuid, self._box.memory_max)
        try:
            block = self._helper.run("restore", *args).strip()
        except HelperError as error:
            if error.status != RESTORE_MISSING:
                raise
            block = self._helper.run("start", *args).strip()
        self._store.set_block(ticket.identifier, block)
        return replace(ticket, tern_block=block)

    def _resume(self, ticket: Ticket) -> Ticket | None:
        if self._is_live(ticket):
            return ticket
        try:
            block = self._helper.run(
                "restore", ticket.identifier, ticket.project, ticket.session_uuid, self._box.memory_max
            ).strip()
        except HelperError as error:
            if error.status != RESTORE_MISSING:
                raise
            self._post_quietly(ticket.session_id, {"type": "error", "body": "The agent session is gone. The ticket is closed."})
            self._store.set_phase(ticket.identifier, "closed")
            self._unwatch(ticket.identifier)
            return None
        self._store.set_block(ticket.identifier, block)
        self._post_quietly(ticket.session_id, {"type": "thought", "body": f"Resumed on {self._box.name} after a restart"})
        return replace(ticket, tern_block=block)

    def _is_live(self, ticket: Ticket) -> bool:
        return ticket.tern_block is not None and ticket.tern_block in session_blocks(self._helper.ls(), ticket.identifier)

    def _closed_upstream(self, ticket: Ticket) -> bool:
        with self._io:
            session = self._linear.fetch_session(ticket.session_id)
        if session.issue is None or session.issue.state_type not in CLOSED_STATE_TYPES:
            return False
        self._helper.run("cleanup", ticket.identifier, ticket.project)
        self._unwatch(ticket.identifier)
        folder = self._handoff / ticket.identifier
        if folder.exists():
            shutil.rmtree(folder)
        self._store.set_phase(ticket.identifier, "closed")
        return True

    def _catch_up(self, ticket: Ticket) -> None:
        with self._io:
            activities = self._linear.recent_activities(ticket.session_id, RECENT_LIMIT)
        for activity in reversed(activities):
            if activity.kind == "prompt" and activity.prompt_author_id in self._allowed:
                job = Job(f"activity-{activity.id}", ticket.session_id, "prompted", activity.id)
                if self._store.enqueue(job, acked=True):
                    self.schedule(ticket.session_id)

    def _send(self, ticket: Ticket, text: str) -> None:
        if ticket.tern_block is None:
            raise JobFailed("the ticket has no agent block")
        self._helper.run("send", ticket.identifier, ticket.tern_block, ticket.session_uuid, stdin=text)

    def _attachments(self, identifier: str, texts: Sequence[str], prefix: str) -> tuple[list[Path], list[tuple[str, str]]]:
        folder = self._handoff / identifier
        folder.mkdir(parents=True, exist_ok=True)
        matches = [match for text in texts for match in ATTACHMENT.finditer(text)]
        if len(matches) > ATTACHMENT_MAX_FILES:
            log.warning("%s: using the first %d of %d attachments", identifier, ATTACHMENT_MAX_FILES, len(matches))
        files: list[Path] = []
        transcripts: list[tuple[str, str]] = []
        budget = ATTACHMENT_TOTAL_BYTES
        for index, match in enumerate(matches[:ATTACHMENT_MAX_FILES]):
            if budget <= 0:
                log.warning("%s: attachment budget spent; skipping the rest", identifier)
                break
            dest = folder / f"{prefix}-{index}-{_safe_name(match.group(1))}"
            with self._io:
                budget -= self._linear.download(match.group(2), dest, min(ATTACHMENT_MAX_BYTES, budget))
            files.append(dest)
            if dest.suffix.lower() in render.AUDIO_SUFFIXES:
                transcripts.append((dest.name, self._transcribe(dest)))
        return files, transcripts

    def _transcribe(self, path: Path) -> str:
        try:
            return render.transcribe(path, self._whisper)
        except render.TranscribeError as error:
            return f"(transcription failed: {error})"

    def _in_progress(self, ticket: Ticket) -> None:
        try:
            with self._io:
                self._linear.set_issue_state(ticket.issue_id, ticket.team_id, IN_PROGRESS)
        except Exception as error:
            if not isinstance(error, LinearFailure):
                raise
            log.warning("%s: could not move the issue to %s: %s", ticket.identifier, IN_PROGRESS, error)

    def _post(self, session_id: str, content: Mapping[str, str]) -> None:
        with self._io:
            self._linear.create_activity(session_id, content)

    def _post_quietly(self, session_id: str, content: Mapping[str, str]) -> None:
        try:
            self._post(session_id, content)
        except Exception as error:
            if not isinstance(error, LinearFailure):
                raise
            log.warning("%s: could not post %s: %s", session_id, content.get("type"), error)

    def _watch(self, ticket: Ticket) -> None:
        if self._watcher is None or ticket.phase not in OPEN_PHASES or ticket.identifier in self._suspended:
            return
        try:
            self._watcher.watch(ticket.identifier, ticket.session_uuid, ticket.log_offset)
        except HelperError as error:
            log.warning("%s: watch request failed; the watch restart adds it again: %s", ticket.identifier, error)

    def _unwatch(self, identifier: str) -> None:
        if self._watcher is None:
            return
        try:
            self._watcher.unwatch(identifier)
        except HelperError as error:
            log.warning("%s: unwatch request failed: %s", identifier, error)

    def _on_watch_line(self, line: WatchLine) -> None:
        with self._liveness.busy("watch"), self._io:
            self._watch_delay = 1.0
            if line.ticket in self._suspended:
                return
            ticket = self._store.ticket(line.ticket)
            if ticket is None:
                return
            events = [] if line.line is None else decode_line(line.line)
            if not events:
                self._store.set_feed(ticket.identifier, line.offset, ticket.last_output_mtime)
                return
            newest = [ticket.last_output_mtime]

            def images() -> list[OutputImage]:
                return self._images(ticket, newest)

            try:
                outcome = self._bridge.feed(_ref(ticket), events, images, frozenset(ticket.pr_urls))
            except Exception as error:
                if not isinstance(error, LinearFailure):
                    raise
                self._bridge_failed(ticket, line, error)
                return
            self._store.set_feed(ticket.identifier, line.offset, newest[0])
            if outcome is not None:
                self._apply(ticket, outcome)

    def _bridge_failed(self, ticket: Ticket, line: WatchLine, failure: LinearFailure) -> None:
        if not failure.retryable:
            log.warning("%s: dropped a log event after Linear error %s", ticket.identifier, failure.status)
            self._store.set_feed(ticket.identifier, line.offset, ticket.last_output_mtime)
            return
        self._suspended.add(ticket.identifier)
        self._unwatch(ticket.identifier)
        threading.Timer(self._suspend_s, self._resume_watch, args=(ticket.identifier,)).start()

    def _resume_watch(self, identifier: str) -> None:
        with self._io:
            self._suspended.discard(identifier)
            ticket = self._store.ticket(identifier)
            if ticket is not None:
                self._watch(ticket)

    def _apply(self, ticket: Ticket, outcome: TurnOutcome) -> None:
        fresh = [url for url in outcome.pr_urls if url not in ticket.pr_urls]
        if fresh:
            self._store.add_pr_urls(ticket.identifier, fresh)
        if outcome.sentinel == "done" and (ticket.pr_urls or fresh):
            self._store.set_phase(ticket.identifier, "review")

    def _images(self, ticket: Ticket, newest: list[int]) -> list[OutputImage]:
        outputs = [
            output
            for output in self._helper.outputs(ticket.identifier, ticket.last_output_mtime)
            if output.mtime_ns > ticket.last_output_mtime
        ]
        for output in outputs:
            newest[0] = max(newest[0], output.mtime_ns)
        return [OutputImage(output.name, output.data) for output in outputs]

    def _watch_restart(self) -> None:
        if self._closing.is_set():
            return
        try:
            watcher = self._helper.watch(self._on_watch_line, self._on_watch_exit)
        except OSError as error:
            log.warning("watch: could not start the helper: %s", error)
            self._on_watch_exit()
            return
        with self._io:
            self._watcher = watcher
            for ticket in self._store.open_tickets():
                self._watch(ticket)

    def _on_watch_exit(self) -> None:
        if self._closing.is_set():
            return
        delay = self._watch_delay
        log.warning("watch: helper exited; restarting in %gs", delay)
        self._watch_delay = min(self._watch_delay * 2, WATCH_BACKOFF_MAX_S)
        threading.Timer(delay, self._watch_restart).start()

    def _lane(self, session_id: str) -> threading.RLock:
        with self._lanes_lock:
            return self._lanes.setdefault(session_id, threading.RLock())

    def _tick(self) -> None:
        while not self._closing.wait(1.0):
            with self._liveness.busy("tick"):
                try:
                    with self._io:
                        self._bridge.flush_due()
                except Exception:
                    log.exception("tick: flushing pending posts failed")

    def _watchdog(self) -> None:
        while not self._closing.wait(WATCHDOG_S):
            if self._liveness.healthy(STALL_S):
                self._notify("WATCHDOG=1")
            else:
                log.error("a worker loop is stalled; withholding the watchdog ping")


def verify_identity(linear: WorkerLinear, organization_id: str) -> str:
    app_user_id, org = linear.viewer()
    if org != organization_id:
        raise WorkerError(f"Linear organization {org} does not match the worker credentials")
    return app_user_id


def _ref(ticket: Ticket) -> TicketRef:
    return TicketRef(identifier=ticket.identifier, issue_id=ticket.issue_id, team_id=ticket.team_id, session_id=ticket.session_id)


def _repo_map(project: ProjectSpec, prepared: Prepared) -> dict[str, tuple[str, str, bool]]:
    repos: dict[str, tuple[str, str, bool]] = {}
    for repo in project.repos:
        path = prepared.repos.get(repo.key)
        branch = prepared.branches.get(repo.key)
        if path is None or branch is None:
            raise JobFailed(f"the helper did not prepare repo {repo.key}")
        repos[repo.key] = (path, branch, repo.offload)
    return repos


def _delegation_prompt(activities: Sequence[ActivityInfo]) -> list[str]:
    return [activity.id for activity in activities if activity.kind == "prompt"][-1:]


def _slug(title: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")[:40].strip("-") or "ticket"


def _safe_name(name: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-.")
    return cleaned[-80:] or "file"


def _is_failure(error: Exception) -> bool:
    return isinstance(error, (JobFailed, HelperError, LinearFailure))


def _is_retryable(error: Exception) -> bool:
    return isinstance(error, LinearFailure) and error.retryable


def _report(future: Future[None]) -> None:
    error = future.exception()
    if error is not None:
        log.error("background work failed", exc_info=error)


def _arguments(argv: Sequence[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="linear-agent-worker")
    parser.add_argument("--box", required=True)
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument("--credentials", type=Path)
    parser.add_argument("--state-dir", type=Path)
    parser.add_argument("--handoff-dir", type=Path, default=DEFAULT_HANDOFF)
    parser.add_argument("--helper", default=DEFAULT_HELPER)
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")
    args = _arguments(argv)
    credentials_dir = os.environ.get("CREDENTIALS_DIRECTORY")
    credentials_path = Path(credentials_dir) / "worker-credentials.json" if credentials_dir else args.credentials
    state_dir = Path(os.environ["STATE_DIRECTORY"]) if "STATE_DIRECTORY" in os.environ else args.state_dir
    if credentials_path is None or state_dir is None:
        raise WorkerError("worker needs credentials and a state directory")
    config = load_config(args.config)
    box = config.boxes.get(args.box)
    if box is None:
        raise WorkerError(f"box {args.box} is not in the config")
    credentials = load_worker_credentials(credentials_path)

    from linear_agents.linear_api import LinearClient

    linear = LinearClient(
        client_id=credentials.client_id,
        client_secret=credentials.client_secret,
        state_dir=state_dir,
    )
    app_user_id = verify_identity(linear, credentials.organization_id)
    store = Store(state_dir / "worker.db")
    hub = HubClient(box.hub_url, box.name, credentials.box_token)
    worker = Worker(
        box=box,
        config=config,
        app_user_id=app_user_id,
        linear=linear,
        bridge=Bridge(linear, clock=time.monotonic),
        store=store,
        helper=Helper(shlex.split(args.helper)),
        handoff=args.handoff_dir,
        clock=time.monotonic,
        notify=sdnotify.notify,
    )
    worker.start()
    try:
        worker.serve(hub)
    finally:
        worker.close()
        hub.close()
        store.close()
    return 0
