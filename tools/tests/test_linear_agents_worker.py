import importlib
import json
import sys
import tempfile
import threading
import unittest
from collections.abc import Callable, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"))
cfg = importlib.import_module("linear_agents.config")
helper_mod = importlib.import_module("linear_agents.worker_helper")
hub_mod = importlib.import_module("linear_agents.worker_hub")
linear_api = importlib.import_module("linear_agents.linear_api")
render = importlib.import_module("linear_agents.render")
store_mod = importlib.import_module("linear_agents.worker_store")
worker = importlib.import_module("linear_agents.worker")

BLOCK = "4294967299"
BOX = cfg.BoxSpec(
    name="box-a",
    max_sessions=1,
    memory_max="4G",
    whisper_model="/models/base.bin",
    hub_url="http://hub.invalid",
)
PROJECT = cfg.ProjectSpec(
    name="api",
    boxes=("box-a",),
    loopback_ports=(),
    repos=(cfg.RepoSpec(key="api", repo="org/api", offload=False),),
)
CONFIG = cfg.AgentsConfig(
    team_key="ABC",
    boxes={"box-a": BOX},
    allowed_user_ids=frozenset({"user-1"}),
    projects={"api": PROJECT},
    fallback_delay_s=60,
)
ISSUE = linear_api.IssueInfo(
    id="issue-1",
    identifier="ABC-1",
    title="Fix login",
    description="Make login work",
    url="https://linear.app/x/issue/ABC-1",
    team_id="team-1",
    project_name="api",
    labels=(),
    state_type="started",
)
SESSION = linear_api.SessionInfo(
    id="s1",
    status="active",
    creator_id="user-1",
    app_user_id="app-user",
    issue=ISSUE,
    source_comment_body=None,
    issue_creator_id="user-1",
    description_editor_ids=(),
    source_comment_author_id=None,
    description_edits_attributed=True,
)
TOOL_LINE = json.dumps(
    {
        "type": "message",
        "message": {
            "role": "assistant",
            "stopReason": "toolUse",
            "content": [{"type": "toolCall", "name": "bash", "arguments": {"command": "pytest"}}],
        },
    }
)


def ticket_row(
    phase: str = "implementing",
    identifier: str = "ABC-1",
    issue_id: str = "issue-1",
    session_id: str = "s1",
    session_uuid: str = "uuid-1",
) -> store_mod.Ticket:
    return store_mod.Ticket(
        identifier=identifier,
        issue_id=issue_id,
        team_id="team-1",
        session_id=session_id,
        project="api",
        phase=phase,
        session_uuid=session_uuid,
        tern_block=BLOCK,
        branches={"api": "linear/abc-1"},
        offload_repos=("api",),
        log_offset=0,
        pr_urls=(),
        last_output_mtime=0,
    )


def prompt(activity_id: str, author: str | None, body: str) -> linear_api.ActivityInfo:
    return linear_api.ActivityInfo(
        id=activity_id,
        session_id="s1",
        prompt_author_id=author,
        signal=None,
        kind="prompt",
        body=body,
        created_at="2026-01-01T00:00:00Z",
    )


class StopServing(Exception):
    pass


class FakeClock:
    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.now += seconds


class FakeLinear:
    def __init__(self) -> None:
        self.org = "org-1"
        self.session = SESSION
        self.activities: dict[str, linear_api.ActivityInfo] = {}
        self.recent: list[linear_api.ActivityInfo] = []
        self.posts: list[tuple[str, dict[str, str]]] = []
        self.states: list[tuple[str, str, str]] = []
        self.downloads: list[tuple[str, int]] = []
        self.sizes: dict[str, int] = {}

    def viewer(self) -> tuple[str, str]:
        return ("app-user", self.org)

    def fetch_session(self, session_id: str) -> linear_api.SessionInfo:
        return self.session

    def fetch_activity(self, activity_id: str) -> linear_api.ActivityInfo:
        return self.activities[activity_id]

    def recent_activities(self, session_id: str, limit: int) -> list[linear_api.ActivityInfo]:
        return self.recent

    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None:
        self.posts.append((session_id, dict(content)))

    def set_issue_state(self, issue_id: str, team_id: str, state_name: str) -> None:
        self.states.append((issue_id, team_id, state_name))

    def download(self, url: str, dest: Path, max_bytes: int) -> int:
        self.downloads.append((url, max_bytes))
        dest.write_bytes(b"data")
        return self.sizes.get(url, 4)


class FakeWatcher:
    def __init__(self, on_line: Callable[[helper_mod.WatchLine], None]) -> None:
        self.on_line = on_line
        self.watched: list[tuple[str, str, int]] = []
        self.unwatched: list[str] = []

    def watch(self, ticket: str, session_uuid: str, offset: int) -> None:
        self.watched.append((ticket, session_uuid, offset))

    def unwatch(self, ticket: str) -> None:
        self.unwatched.append(ticket)

    def close(self) -> None:
        return None


class FakeHelper:
    def __init__(self) -> None:
        self.calls: list[tuple[tuple[str, ...], str | None]] = []
        self.blocks: dict[str, list[str]] = {"ABC-1": [BLOCK]}
        self.restorable = False
        self.restore_errors: dict[str, Exception] = {}
        self.prepare_error: Exception | None = None
        self.start_error: Exception | None = None
        self.watchers: list[FakeWatcher] = []

    def prepare(self, ticket: str, project: str, slug: str) -> helper_mod.Prepared:
        self.calls.append((("prepare", ticket, project, slug), None))
        if self.prepare_error is not None:
            raise self.prepare_error
        return helper_mod.Prepared(
            f"/work/{ticket}",
            {"api": f"/work/{ticket}/api"},
            {"api": "linear/abc-1"},
        )

    def run(self, *args: str, stdin: str | None = None) -> str:
        self.calls.append((args, stdin))
        if args[0] == "restore":
            error = self.restore_errors.get(args[1])
            if error is not None:
                raise error
            if not self.restorable:
                raise helper_mod.HelperError("session is gone", 3)
            return BLOCK
        if args[0] == "start":
            if self.start_error is not None:
                raise self.start_error
            return BLOCK
        return ""

    def ls(self) -> str:
        return json.dumps(
            {
                "sessions": [
                    {"name": name, "tabs": [{"blocks": [{"id": int(block)} for block in blocks]}]}
                    for name, blocks in self.blocks.items()
                ]
            }
        )

    def outputs(self, ticket: str, since_ns: int) -> list[helper_mod.Output]:
        return []

    def watch(
        self, on_line: Callable[[helper_mod.WatchLine], None], on_exit: Callable[[], None]
    ) -> FakeWatcher:
        watcher = FakeWatcher(on_line)
        self.watchers.append(watcher)
        return watcher

    def verbs(self, name: str) -> list[tuple[str, ...]]:
        return [args for args, _ in self.calls if args[0] == name]

    def sent(self) -> list[str]:
        return [stdin for args, stdin in self.calls if args[0] == "send" and stdin is not None]


class FakeBridge:
    def __init__(self) -> None:
        self.error: Exception | None = None
        self.flush_error: Exception | None = None
        self.flushed = threading.Event()
        self.fed: list[str] = []

    def feed(
        self,
        ticket: store_mod.Ticket,
        events: Sequence[object],
        images: Sequence[Path],
        known_prs: Sequence[str],
    ) -> None:
        if self.error is not None:
            raise self.error
        self.fed.append(ticket.identifier)

    def flush_due(self) -> None:
        if self.flush_error is not None:
            error = self.flush_error
            self.flush_error = None
            raise error
        self.flushed.set()


class FakeHub:
    def __init__(
        self,
        jobs: Sequence[hub_mod.HubJob] = (),
        ack_errors: Sequence[Exception] = (),
    ) -> None:
        self.jobs = list(jobs)
        self.ack_errors = list(ack_errors)
        self.polls: list[tuple[int, bool]] = []
        self.acked: list[int] = []
        self.ack_attempts = 0

    def heartbeat(self) -> None:
        return None

    def poll(self, wait_s: int, created: bool) -> hub_mod.HubJob | None:
        self.polls.append((wait_s, created))
        if not self.jobs:
            raise StopServing
        return self.jobs.pop(0)

    def ack(self, job_id: int) -> None:
        self.ack_attempts += 1
        if self.ack_errors:
            raise self.ack_errors.pop(0)
        self.acked.append(job_id)


class BlockingPrepare(FakeHelper):
    def __init__(self) -> None:
        super().__init__()
        self.entered = threading.Event()
        self.release = threading.Event()

    def prepare(self, ticket: str, project: str, slug: str) -> helper_mod.Prepared:
        if not self.entered.is_set():
            self.entered.set()
            self.release.wait(5)
        return super().prepare(ticket, project, slug)


class ReplacingStore(store_mod.Store):
    def __init__(self, path: Path, replacement: store_mod.Ticket) -> None:
        super().__init__(path)
        self.replacement = replacement
        self.reads = 0

    def ticket(self, identifier: str) -> store_mod.Ticket | None:
        self.reads += 1
        found = super().ticket(identifier)
        if self.reads == 1:
            self.put_ticket(self.replacement)
        return found


class WorkerTest(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.handoff = self.root / "handoff"
        self.handoff.mkdir()
        self.linear = FakeLinear()
        self.bridge = FakeBridge()
        self.helper = FakeHelper()
        self.clock = FakeClock()
        self.store = store_mod.Store(self.root / "worker.db")
        self.addCleanup(self.store.close)

    def make_worker(
        self,
        helper: FakeHelper,
        config: cfg.AgentsConfig = CONFIG,
        box: cfg.BoxSpec = BOX,
    ) -> worker.Worker:
        instance = worker.Worker(
            box=box,
            config=config,
            app_user_id="app-user",
            linear=self.linear,
            bridge=self.bridge,
            store=self.store,
            helper=helper,
            handoff=self.handoff,
            clock=self.clock,
            notify=lambda message: None,
            sleep=self.clock.sleep,
            lanes=0,
            suspend_s=0.0,
        )
        self.addCleanup(instance.close)
        instance.start()
        return instance

    def ticket_now(self) -> store_mod.Ticket:
        ticket = self.store.ticket("ABC-1")
        if ticket is None:
            self.fail("ticket ABC-1 missing")
        return ticket

    def test_creator_not_allowed_is_rejected_without_helper_call(self) -> None:
        self.linear.session = replace(SESSION, creator_id="stranger")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(1, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "error", "body": "Rejected: the session creator is not allowed"})],
        )
        self.assertIsNone(self.store.next_job("s1"))

    def test_reply_from_unlisted_author_is_not_delivered(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a1"] = prompt("a1", "stranger", "do it")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(2, "prompted", "s1", "a1"))
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(self.linear.posts, [])

    def test_project_not_allowed_on_this_box_is_rejected(self) -> None:
        config = replace(CONFIG, projects={"api": replace(PROJECT, boxes=("box-b",))})
        instance = self.make_worker(self.helper, config)
        instance.accept(FakeHub(), hub_mod.HubJob(3, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "error", "body": "Rejected: project api does not run on box-a"})],
        )

    def test_organization_mismatch_refuses_to_start(self) -> None:
        self.linear.org = "org-2"
        with self.assertRaises(worker.WorkerError):
            worker.verify_identity(self.linear, "org-1")

    def test_organization_match_returns_app_user(self) -> None:
        self.assertEqual(worker.verify_identity(self.linear, "org-1"), "app-user")

    def test_full_box_polls_without_created(self) -> None:
        self.store.put_ticket(ticket_row())
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        with self.assertRaises(StopServing):
            instance.serve(hub)
        self.assertEqual(hub.polls, [(worker.POLL_WAIT_S, False)])

    def test_free_box_polls_for_created(self) -> None:
        self.store.put_ticket(ticket_row("closed"))
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        with self.assertRaises(StopServing):
            instance.serve(hub)
        self.assertEqual(hub.polls, [(worker.POLL_WAIT_S, True)])

    def test_crash_before_start_keeps_inbox_row_and_restart_starts_once(self) -> None:
        self.helper.prepare_error = RuntimeError("killed")
        instance = self.make_worker(self.helper)
        hub = FakeHub([hub_mod.HubJob(7, "created", "s1", None)])
        with self.assertRaises(RuntimeError):
            instance.serve(hub)
        self.assertEqual(hub.acked, [7])
        self.assertIsNotNone(self.store.next_job("s1"))
        claimed_uuid = self.ticket_now().session_uuid
        restarted = FakeHelper()
        restart = self.make_worker(restarted)
        restart.reconcile()
        self.assertEqual(restarted.verbs("start"), [("start", "ABC-1", "api", claimed_uuid, "4G")])
        self.assertIsNone(self.store.next_job("s1"))

    def test_acked_job_is_not_started_again_after_restart(self) -> None:
        instance = self.make_worker(self.helper)
        hub = FakeHub([hub_mod.HubJob(8, "created", "s1", None)])
        with self.assertRaises(StopServing):
            instance.serve(hub)
        self.assertEqual(hub.acked, [8])
        self.assertEqual(len(self.helper.verbs("start")), 1)
        restarted = FakeHelper()
        restart = self.make_worker(restarted)
        restart.reconcile()
        self.assertEqual(restarted.verbs("start"), [])
        self.assertEqual(restarted.verbs("restore"), [])

    def test_go_in_planning_sends_approved_text_and_moves_to_implementing(self) -> None:
        self.store.put_ticket(ticket_row("planning"))
        self.linear.activities["a3"] = prompt("a3", "user-1", "  GO\n")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(9, "prompted", "s1", "a3"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("[linear:done]", sent[0])
        self.assertEqual(self.ticket_now().phase, "implementing")
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "In Progress")])

    def test_other_replies_are_forwarded_with_files_and_transcripts(self) -> None:
        self.store.put_ticket(ticket_row())
        body = (
            "![shot.png](https://uploads.linear.app/f/shot.png) "
            "[memo.m4a](https://uploads.linear.app/f/memo.m4a)"
        )
        self.linear.activities["a4"] = prompt("a4", "user-1", body)
        instance = self.make_worker(self.helper)
        with mock.patch.object(render, "transcribe", return_value="buy milk") as transcribe:
            instance.accept(FakeHub(), hub_mod.HubJob(10, "prompted", "s1", "a4"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("a4-0-shot.png", sent[0])
        self.assertIn("a4-1-memo.m4a", sent[0])
        self.assertIn("buy milk", sent[0])
        self.assertEqual(transcribe.call_count, 1)
        self.assertEqual(len(self.linear.downloads), 2)

    def test_reply_sends_the_ticket_session_uuid_to_the_helper(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a5"] = prompt("a5", "user-1", "use the staging box")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(11, "prompted", "s1", "a5"))
        self.assertEqual(self.helper.verbs("send"), [("send", "ABC-1", BLOCK, "uuid-1")])

    def test_reconcile_restores_dead_block_and_posts_resumed(self) -> None:
        self.store.put_ticket(ticket_row())
        self.helper.blocks = {}
        self.helper.restorable = True
        instance = self.make_worker(self.helper)
        instance.reconcile()
        self.assertEqual(
            self.helper.verbs("restore"), [("restore", "ABC-1", "api", "uuid-1", "4G")]
        )
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "thought", "body": "Resumed on box-a after a restart"})],
        )

    def test_restore_exit_three_posts_error_and_closes_ticket(self) -> None:
        self.store.put_ticket(ticket_row())
        self.helper.blocks = {}
        self.helper.restorable = False
        instance = self.make_worker(self.helper)
        instance.reconcile()
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "error", "body": "The agent session is gone. The ticket is closed."})],
        )
        self.assertEqual(self.ticket_now().phase, "closed")
        self.assertEqual(self.helper.watchers[0].unwatched, ["ABC-1"])

    def test_missed_prompt_from_recent_activities_is_delivered_once(self) -> None:
        self.store.put_ticket(ticket_row())
        missed = prompt("a2", "user-1", "also add tests")
        self.linear.recent = [missed]
        self.linear.activities["a2"] = missed
        instance = self.make_worker(self.helper)
        instance.reconcile()
        instance.reconcile()
        self.assertEqual(len(self.helper.sent()), 1)

    def test_rejected_reply_is_not_redelivered_by_catch_up_after_the_ticket_reopens(self) -> None:
        self.store.put_ticket(ticket_row("closed"))
        self.linear.activities["a3"] = prompt("a3", "user-1", "go")
        self.linear.recent = [self.linear.activities["a3"]]
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(12, "prompted", "s1", "a3"))
        self.assertTrue(self.store.seen("a3"))
        self.store.set_phase("ABC-1", "planning")
        instance.reconcile()
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(self.ticket_now().phase, "planning")

    def test_failed_feed_keeps_log_offset_and_unwatches(self) -> None:
        self.store.put_ticket(ticket_row())
        self.bridge.error = linear_api.LinearError("rate limited", status=429, retryable=True, body="")
        self.make_worker(self.helper)
        self.helper.watchers[0].on_line(helper_mod.WatchLine("ABC-1", 5, TOOL_LINE))
        self.assertEqual(self.ticket_now().log_offset, 0)
        self.assertEqual(self.helper.watchers[0].unwatched, ["ABC-1"])

    def test_successful_feed_advances_log_offset(self) -> None:
        self.store.put_ticket(ticket_row())
        self.make_worker(self.helper)
        self.helper.watchers[0].on_line(helper_mod.WatchLine("ABC-1", 9, TOOL_LINE))
        self.assertEqual(self.bridge.fed, ["ABC-1"])
        self.assertEqual(self.ticket_now().log_offset, 9)

    def test_completed_issue_is_cleaned_up_and_closed(self) -> None:
        self.store.put_ticket(ticket_row())
        folder = self.handoff / "ABC-1"
        folder.mkdir()
        (folder / "prompt.md").write_text("old")
        self.linear.session = replace(SESSION, issue=replace(ISSUE, state_type="completed"))
        instance = self.make_worker(self.helper)
        instance.reconcile()
        self.assertEqual(self.helper.verbs("cleanup"), [("cleanup", "ABC-1", "api")])
        self.assertEqual(self.ticket_now().phase, "closed")
        self.assertFalse((folder / "prompt.md").exists())

    def test_transient_ack_failures_are_retried_until_the_job_runs(self) -> None:
        hub = FakeHub(ack_errors=[hub_mod.HubError("hub down"), hub_mod.HubError("hub down")])
        instance = self.make_worker(self.helper)
        instance.accept(hub, hub_mod.HubJob(12, "created", "s1", None))
        self.assertEqual(hub.ack_attempts, 3)
        self.assertEqual(hub.acked, [12])
        self.assertEqual(len(self.helper.verbs("prepare")), 1)

    def test_ack_retries_stop_at_the_deadline_and_leave_the_job_for_redelivery(self) -> None:
        hub = FakeHub(ack_errors=[hub_mod.HubError("hub down") for _ in range(20)])
        instance = self.make_worker(self.helper)
        instance.accept(hub, hub_mod.HubJob(13, "created", "s1", None))
        self.assertEqual(hub.ack_attempts, 8)
        self.assertEqual(self.clock.now, 39.0)
        self.assertEqual(hub.acked, [])
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(self.store.active_count(), 0)
        self.assertIsNone(self.store.next_job("s1"))

    def test_staged_job_whose_ack_reply_was_lost_runs_after_restart(self) -> None:
        self.store.enqueue(store_mod.Job("15", "s1", "created", None), acked=False)
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        with self.assertRaises(StopServing):
            instance.serve(hub)
        self.assertEqual(hub.acked, [15])
        self.assertEqual(len(self.helper.verbs("prepare")), 1)
        self.assertIsNone(self.store.next_job("s1"))

    def test_staged_job_the_hub_no_longer_has_is_dropped_on_restart(self) -> None:
        self.store.enqueue(store_mod.Job("16", "s1", "created", None), acked=False)
        instance = self.make_worker(self.helper)
        hub = FakeHub(ack_errors=[hub_mod.JobGone("job gone")])
        with self.assertRaises(StopServing):
            instance.serve(hub)
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(self.store.staged(), [])
        self.assertEqual(self.store.active_count(), 0)

    def test_job_gone_on_ack_drops_the_job_without_running_it(self) -> None:
        hub = FakeHub(ack_errors=[hub_mod.JobGone("job gone")])
        instance = self.make_worker(self.helper)
        instance.accept(hub, hub_mod.HubJob(14, "created", "s1", None))
        self.assertEqual(hub.ack_attempts, 1)
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(self.store.active_count(), 0)
        self.assertIsNone(self.store.next_job("s1"))

    def test_redelivered_created_job_after_success_does_not_start_again(self) -> None:
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(11, "created", "s1", None))
        instance.accept(hub, hub_mod.HubJob(11, "created", "s1", None))
        self.assertEqual(hub.acked, [11, 11])
        self.assertEqual(len(self.helper.verbs("prepare")), 1)
        self.assertEqual(len(self.helper.verbs("start")), 1)
        self.assertEqual(len(self.helper.watchers[0].watched), 1)

    def test_block_match_is_exact_per_session(self) -> None:
        self.store.put_ticket(ticket_row())
        self.helper.blocks = {"ABC-1": ["42949672990"], "ABC-2": [BLOCK]}
        self.helper.restorable = True
        instance = self.make_worker(self.helper)
        instance.reconcile()
        self.assertEqual(
            self.helper.verbs("restore"), [("restore", "ABC-1", "api", "uuid-1", "4G")]
        )
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "thought", "body": "Resumed on box-a after a restart"})],
        )

    def test_reconcile_failure_in_one_ticket_does_not_block_another(self) -> None:
        self.store.put_ticket(ticket_row())
        self.store.put_ticket(
            ticket_row(identifier="ABC-2", issue_id="issue-2", session_id="s2", session_uuid="uuid-2")
        )
        self.helper.blocks = {}
        self.helper.restorable = True
        self.helper.restore_errors = {"ABC-1": helper_mod.HelperError("boom", 1)}
        instance = self.make_worker(self.helper)
        instance.reconcile()
        self.assertCountEqual(
            self.linear.posts,
            [
                ("s1", {"type": "error", "body": "Worker check failed on box-a: boom"}),
                ("s2", {"type": "thought", "body": "Resumed on box-a after a restart"}),
            ],
        )
        instance.reconcile()
        self.assertEqual(
            [post for post in self.linear.posts if post[0] == "s1"],
            [("s1", {"type": "error", "body": "Worker check failed on box-a: boom"})],
        )

    def test_start_failure_closes_the_ticket_and_removes_its_folder(self) -> None:
        self.helper.start_error = helper_mod.HelperError("start failed", 1)
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(21, "created", "s1", None))
        self.assertEqual(self.helper.verbs("cleanup"), [("cleanup", "ABC-1", "api")])
        self.assertEqual(self.ticket_now().phase, "closed")
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "error", "body": "Worker failed: start failed"})],
        )
        self.assertEqual(self.store.active_count(), 0)
        self.assertIsNone(self.store.next_job("s1"))
        self.assertFalse((self.handoff / "ABC-1").exists())

    def test_created_job_for_a_running_ticket_only_rewatches(self) -> None:
        instance = self.make_worker(self.helper)
        self.store.put_ticket(ticket_row())
        instance.accept(FakeHub(), hub_mod.HubJob(31, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(self.helper.verbs("restore"), [])
        self.assertEqual(self.helper.verbs("start"), [])
        self.assertEqual(self.helper.watchers[0].watched, [("ABC-1", "uuid-1", 0)])
        self.assertEqual(self.linear.posts, [])

    def test_second_session_for_an_issue_with_a_running_ticket_takes_it_over(self) -> None:
        instance = self.make_worker(self.helper)
        self.store.put_ticket(ticket_row("review"))
        self.linear.session = replace(
            SESSION, id="s2", source_comment_body="ok you can merge", source_comment_author_id="user-1"
        )
        instance.accept(FakeHub(), hub_mod.HubJob(32, "created", "s2", None))
        self.assertEqual(self.linear.posts, [])
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(self.helper.verbs("start"), [])
        ticket = self.ticket_now()
        self.assertEqual((ticket.session_id, ticket.phase), ("s2", "implementing"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("ok you can merge", sent[0])

    def test_assigning_a_running_ticket_without_a_comment_sends_a_continue_prompt(self) -> None:
        self.store.put_ticket(ticket_row("planning"))
        self.linear.session = replace(SESSION, id="s2")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(37, "created", "s2", None))
        self.assertEqual(self.helper.sent(), ["User reply:\nThe issue was delegated to you again. Continue with it."])

    def test_after_a_takeover_replies_reach_the_agent_only_through_the_new_session(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.session = replace(
            SESSION, id="s2", source_comment_body="ok you can merge", source_comment_author_id="user-1"
        )
        self.linear.activities["a7"] = replace(prompt("a7", "user-1", "also add tests"), session_id="s2")
        self.linear.activities["a8"] = prompt("a8", "user-1", "still there?")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(33, "created", "s2", None))
        instance.accept(hub, hub_mod.HubJob(34, "prompted", "s2", "a7"))
        instance.accept(hub, hub_mod.HubJob(35, "prompted", "s1", "a8"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 2)
        self.assertIn("also add tests", sent[1])
        self.assertEqual(
            self.linear.posts[-1],
            (
                "s1",
                {
                    "type": "error",
                    "body": "Rejected: this session has no running agent on box-a; "
                    "assign the issue to the agent again to start one",
                },
            ),
        )

    def test_takeover_does_not_redeliver_the_delegation_prompt_on_catch_up(self) -> None:
        delegation = replace(prompt("a30", "user-1", "ok you can merge"), session_id="s2")
        self.linear.recent = [delegation]
        self.linear.activities["a30"] = delegation
        self.store.put_ticket(ticket_row("review"))
        self.linear.session = replace(
            SESSION, id="s2", source_comment_body="ok you can merge", source_comment_author_id="user-1"
        )
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(36, "created", "s2", None))
        instance.reconcile()
        self.assertEqual(len(self.helper.sent()), 1)

    def test_relative_whisper_model_is_resolved_under_the_models_directory(self) -> None:
        self.store.put_ticket(ticket_row())
        memo = "[memo.m4a](https://uploads.linear.app/f/memo.m4a)"
        self.linear.activities["a5"] = prompt("a5", "user-1", memo)
        instance = self.make_worker(self.helper, box=replace(BOX, whisper_model="base.bin"))
        with mock.patch.object(render, "transcribe", return_value="hi") as transcribe:
            instance.accept(FakeHub(), hub_mod.HubJob(33, "prompted", "s1", "a5"))
        self.assertEqual(transcribe.call_args.args[1], Path("/opt/whisper.cpp/models/base.bin"))

    def test_seeding_marks_only_the_delegation_prompt_so_a_later_reply_is_delivered(self) -> None:
        delegation = prompt("a10", "user-1", "fix the login")
        reply = prompt("a20", "user-1", "also add tests")
        self.linear.recent = [reply, delegation]
        self.linear.activities["a20"] = reply
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(41, "created", "s1", None))
        self.assertTrue(self.store.seen("a10"))
        self.assertFalse(self.store.seen("a20"))
        instance.accept(hub, hub_mod.HubJob(42, "prompted", "s1", "a20"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("also add tests", sent[0])

    def test_non_ascii_title_slug_falls_back_to_ticket(self) -> None:
        self.linear.session = replace(SESSION, issue=replace(ISSUE, title="修复登录"))
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(51, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [("prepare", "ABC-1", "api", "ticket")])

    def test_untrusted_session_fields_are_rejected_before_any_helper_call(self) -> None:
        cases = (
            (
                replace(SESSION, issue_creator_id="stranger"),
                "the issue was created by someone who is not allowed",
            ),
            (
                replace(SESSION, description_editor_ids=("stranger",)),
                "the description was edited by someone who is not allowed",
            ),
            (
                replace(SESSION, description_edits_attributed=False),
                "the description has an edit that cannot be attributed to an allowed user",
            ),
            (
                replace(
                    SESSION,
                    source_comment_body="please do it",
                    source_comment_author_id="stranger",
                ),
                "the comment that started this session is not from an allowed user",
            ),
        )
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        for job_id, (session, reason) in enumerate(cases, start=61):
            with self.subTest(reason=reason):
                self.linear.session = session
                instance.accept(hub, hub_mod.HubJob(job_id, "created", "s1", None))
                self.assertEqual(
                    self.linear.posts[-1],
                    ("s1", {"type": "error", "body": f"Rejected: {reason}"}),
                )
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(len(self.linear.posts), len(cases))

    def test_issue_pinned_to_another_box_is_rejected_then_pinned_to_this_box_starts(self) -> None:
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        self.linear.session = replace(SESSION, issue=replace(ISSUE, labels=("box:other",)))
        instance.accept(hub, hub_mod.HubJob(71, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [])
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "error", "body": "Rejected: the issue is pinned to other, not box-a"})],
        )
        self.linear.session = replace(SESSION, issue=replace(ISSUE, labels=("box:box-a",)))
        instance.accept(hub, hub_mod.HubJob(72, "created", "s1", None))
        self.assertEqual(self.helper.verbs("prepare"), [("prepare", "ABC-1", "api", "fix-login")])

    def race_for_the_issue(self) -> BlockingPrepare:
        helper = BlockingPrepare()
        instance = self.make_worker(helper)
        with ThreadPoolExecutor(max_workers=1) as pool:
            first = pool.submit(instance.accept, FakeHub(), hub_mod.HubJob(81, "created", "s1", None))
            self.assertTrue(helper.entered.wait(5))
            self.linear.session = replace(SESSION, id="s2")
            try:
                instance.accept(FakeHub(), hub_mod.HubJob(82, "created", "s2", None))
            finally:
                helper.release.set()
            first.result(5)
        return helper

    def test_second_session_on_an_issue_is_refused_while_the_first_session_starts(self) -> None:
        helper = self.race_for_the_issue()
        self.assertEqual(len(helper.verbs("prepare")), 1)
        self.assertEqual(len(helper.verbs("start")), 1)
        self.assertEqual(helper.verbs("cleanup"), [])
        self.assertEqual(
            self.linear.posts,
            [
                (
                    "s2",
                    {
                        "type": "elicitation",
                        "body": "This issue already has a running session on box-a; reply in that thread.",
                    },
                )
            ],
        )
        ticket = self.ticket_now()
        self.assertEqual((ticket.session_id, ticket.phase), ("s1", "planning"))

    def test_closed_ticket_lets_a_new_session_start_on_the_issue(self) -> None:
        self.store.put_ticket(ticket_row("closed"))
        self.linear.session = replace(SESSION, id="s2")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(82, "created", "s2", None))
        self.assertEqual(len(self.helper.verbs("prepare")), 1)
        self.assertEqual(len(self.helper.verbs("start")), 1)
        self.assertEqual(self.linear.posts, [])
        ticket = self.ticket_now()
        self.assertEqual((ticket.session_id, ticket.phase), ("s2", "planning"))

    def test_created_job_stores_the_prepared_branches_on_the_ticket(self) -> None:
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(83, "created", "s1", None))
        self.assertEqual(dict(self.ticket_now().branches), {"api": "linear/abc-1"})

    def test_reconcile_skips_a_ticket_whose_row_was_replaced_after_it_was_read(self) -> None:
        self.store = ReplacingStore(self.root / "replacing.db", ticket_row(session_id="s2", session_uuid="uuid-2"))
        self.addCleanup(self.store.close)
        self.store.put_ticket(ticket_row())
        self.helper.blocks = {}
        self.helper.restorable = True
        self.make_worker(self.helper).reconcile()
        self.assertEqual(self.helper.verbs("restore"), [])
        self.assertEqual(self.linear.posts, [])

    def test_reply_to_a_closed_ticket_tells_the_user_to_assign_the_issue_again(self) -> None:
        self.store.put_ticket(ticket_row("closed"))
        self.linear.activities["a80"] = prompt("a80", "user-1", "still there?")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(80, "prompted", "s1", "a80"))
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(
            self.linear.posts,
            [
                (
                    "s1",
                    {
                        "type": "error",
                        "body": "Rejected: this session has no running agent on box-a; assign the issue to the agent again to start one",
                    },
                )
            ],
        )

    def test_stop_for_a_block_not_listed_under_its_session_is_refused(self) -> None:
        self.store.put_ticket(ticket_row())
        self.helper.blocks = {"ABC-1": ["42949672990"]}
        self.linear.activities["a90"] = replace(prompt("a90", "user-1", "stop"), signal="stop")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(90, "prompted", "s1", "a90"))
        self.assertEqual(self.helper.verbs("stop"), [])
        self.assertEqual(self.linear.posts, [])

    def test_stop_for_a_closed_ticket_is_refused_even_while_its_block_is_listed(self) -> None:
        self.store.put_ticket(ticket_row("closed"))
        self.linear.activities["a91"] = replace(prompt("a91", "user-1", "stop"), signal="stop")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(91, "prompted", "s1", "a91"))
        self.assertEqual(self.helper.verbs("stop"), [])
        self.assertEqual(self.linear.posts, [])

    def test_stop_job_without_a_stop_signal_is_rejected(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a52"] = prompt("a52", "user-1", "stop")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(52, "stop", "s1", "a52"))
        self.assertEqual(self.helper.verbs("stop"), [])
        self.assertEqual(self.linear.posts, [])

    def test_stop_job_for_an_ordinary_prompt_is_not_reserved_so_the_genuine_prompt_delivers(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a54"] = prompt("a54", "user-1", "also add tests")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(54, "stop", "s1", "a54"))
        self.assertFalse(self.store.seen("a54"))
        self.assertEqual(self.helper.verbs("stop"), [])
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(self.linear.posts, [])
        instance.accept(hub, hub_mod.HubJob(55, "prompted", "s1", "a54"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("also add tests", sent[0])

    def test_created_job_with_an_activity_is_not_reserved_so_the_genuine_prompt_delivers(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a9"] = prompt("a9", "user-1", "use the staging box")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(90, "created", "s1", "a9"))
        self.assertFalse(self.store.seen("a9"))
        instance.accept(hub, hub_mod.HubJob(91, "prompted", "s1", "a9"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("use the staging box", sent[0])

    def test_unknown_job_kind_is_not_reserved_so_the_genuine_prompt_delivers(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a8"] = prompt("a8", "user-1", "use the staging box")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(80, "bogus", "s1", "a8"))
        self.assertFalse(self.store.seen("a8"))
        instance.accept(hub, hub_mod.HubJob(81, "prompted", "s1", "a8"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("use the staging box", sent[0])

    def test_stop_signal_stops_the_session_without_sending_a_reply(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a53"] = replace(prompt("a53", "user-1", "stop"), signal="stop")
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(53, "prompted", "s1", "a53"))
        self.assertEqual(self.helper.verbs("stop"), [("stop", "ABC-1", BLOCK)])
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(
            self.linear.posts,
            [("s1", {"type": "response", "body": "Stopped. Reply to continue."})],
        )

    def test_unverified_activity_is_not_marked_seen_and_accepted_one_is(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a60"] = prompt("a60", "stranger", "do it")
        self.linear.activities["a61"] = prompt("a61", "user-1", "do it again")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(60, "prompted", "s1", "a60"))
        self.assertFalse(self.store.seen("a60"))
        instance.accept(hub, hub_mod.HubJob(61, "prompted", "s1", "a61"))
        self.assertTrue(self.store.seen("a61"))
        self.assertEqual(len(self.helper.sent()), 1)

    def test_activity_paired_with_another_session_is_not_reserved_so_the_genuine_job_delivers(self) -> None:
        self.store.put_ticket(ticket_row())
        self.linear.activities["a6"] = prompt("a6", "user-1", "use the staging box")
        instance = self.make_worker(self.helper)
        hub = FakeHub()
        instance.accept(hub, hub_mod.HubJob(13, "prompted", "s2", "a6"))
        self.assertFalse(self.store.seen("a6"))
        self.assertEqual(self.helper.sent(), [])
        self.assertEqual(self.linear.posts, [])
        instance.accept(hub, hub_mod.HubJob(14, "prompted", "s1", "a6"))
        sent = self.helper.sent()
        self.assertEqual(len(sent), 1)
        self.assertIn("use the staging box", sent[0])

    def test_at_most_ten_attachments_are_downloaded_per_message(self) -> None:
        self.store.put_ticket(ticket_row())
        body = " ".join(
            f"![shot{index}.png](https://uploads.linear.app/f/shot{index}.png)" for index in range(12)
        )
        self.linear.activities["a70"] = prompt("a70", "user-1", body)
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(70, "prompted", "s1", "a70"))
        self.assertEqual(len(self.linear.downloads), 10)
        self.assertEqual(len(self.helper.sent()), 1)

    def test_attachment_budget_caps_each_download_at_the_remaining_total(self) -> None:
        self.store.put_ticket(ticket_row())
        big = "https://uploads.linear.app/f/big.bin"
        small = "https://uploads.linear.app/f/small.png"
        self.linear.sizes[big] = 90 * 1024 * 1024
        self.linear.activities["a71"] = prompt(
            "a71", "user-1", f"[big.bin]({big}) [small.png]({small})"
        )
        instance = self.make_worker(self.helper)
        instance.accept(FakeHub(), hub_mod.HubJob(71, "prompted", "s1", "a71"))
        self.assertEqual(
            self.linear.downloads,
            [(big, 25 * 1024 * 1024), (small, 10 * 1024 * 1024)],
        )

    def test_liveness_reports_a_loop_stuck_longer_than_the_limit(self) -> None:
        clock = FakeClock()
        liveness = worker.Liveness(clock)
        with liveness.busy("poll"):
            clock.now = 300.0
            self.assertTrue(liveness.healthy(300.0))
            clock.now = 300.5
            self.assertFalse(liveness.healthy(300.0))
        self.assertTrue(liveness.healthy(300.0))

    def test_tick_loop_keeps_flushing_after_a_failed_flush(self) -> None:
        self.bridge.flush_error = RuntimeError("flush failed")
        self.make_worker(self.helper)
        with self.assertLogs(worker.log, "ERROR"):
            self.assertTrue(self.bridge.flushed.wait(5))


if __name__ == "__main__":
    unittest.main()
