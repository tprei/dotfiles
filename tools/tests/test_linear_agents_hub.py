import hashlib
import hmac
import importlib
import json
import sys
import tempfile
import threading
import time
import unittest
from collections.abc import Callable
from http.client import HTTPConnection, RemoteDisconnected
from http.server import ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"))

store_mod = importlib.import_module("linear_agents.store")
hub_mod = importlib.import_module("linear_agents.hub")
config_mod = importlib.import_module("linear_agents.config")
linear_api_mod = importlib.import_module("linear_agents.linear_api")

PROJECTS = {
    "team_key": "ENG",
    "boxes": {
        "mini": {
            "max_sessions": 2,
            "memory_max": "8G",
            "whisper_model": "base",
            "hub_url": "http://127.0.0.1:3391",
        },
        "openclaw": {
            "max_sessions": 2,
            "memory_max": "16G",
            "whisper_model": "base",
            "hub_url": "http://127.0.0.1:3391",
        },
    },
    "allowed_user_ids": ["user-1"],
    "projects": {
        "dotfiles": {
            "boxes": ["mini", "openclaw"],
            "loopback_ports": [],
            "repos": {"dotfiles": {"repo": "owner/dotfiles", "offload": True}},
        },
    },
    "fallback_delay_s": 30,
}
NOW_MS = 1_800_000_000_000
CREDENTIALS = {
    "webhook_secret": "hook-secret",
    "client_id": "client",
    "client_secret": "client-secret",
    "box_tokens": {"mini": "mini-token", "openclaw": "openclaw-token"},
}


class FakeLinear:
    def __init__(self) -> None:
        self.activities: list[tuple[str, dict[str, str]]] = []
        self.sessions: dict[str, object] = {}
        self.errors: dict[str, Exception] = {}
        self.on_fetch: Callable[[], None] | None = None
        self.summaries: list[object] = []
        self.viewer_up = True

    def fetch_session(self, session_id: str) -> object:
        if self.on_fetch is not None:
            self.on_fetch()
        if session_id in self.errors:
            raise self.errors[session_id]
        return self.sessions[session_id]

    def viewer(self) -> tuple[str, str]:
        if not self.viewer_up:
            raise RuntimeError("linear unreachable")
        return "app-user", "org"

    def list_sessions(self, limit: int) -> list[object]:
        return self.summaries

    def create_activity(self, session_id: str, content: dict[str, str]) -> None:
        self.activities.append((session_id, content))


class StoreTest(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = tempfile.TemporaryDirectory()
        self.store = store_mod.HubStore(Path(self._dir.name) / "hub.db")

    def tearDown(self) -> None:
        self._dir.cleanup()

    def test_created_claim_keeps_existing_session_box(self) -> None:
        self.store.enqueue("created", "s1", None, 1_000.0)
        self.store.route_job(self.store.unrouted_jobs()[0].id, ("mini",), 1_000.0)
        self.assertIsNotNone(self.store.claim("mini", True, 1_000.0, 30))
        self.store.enqueue("prompted", "s1", "act-1", 1_000.0)
        self.store.adopt_prompted(self.store.unrouted_jobs()[0].id, "s1")
        self.store.route_job(self.store.unrouted_jobs()[0].id, ("openclaw",), 1_000.0)
        self.assertIsNotNone(self.store.claim("openclaw", True, 1_000.0, 30))
        self.assertEqual(self.store.session_box("s1"), "mini")

    def _insert_created_job(self, session_id: str, claimed_at: float | None = None) -> None:
        self.store._conn().execute(
            "INSERT INTO jobs(kind, session_id, created_at, routed_at, claimed_at)"
            " VALUES ('created', ?, 1000.0, 1000.0, ?)",
            (session_id, claimed_at),
        )

    def _created_rows_after_reopen(self) -> list[tuple[int, str]]:
        reopened = store_mod.HubStore(Path(self._dir.name) / "hub.db")
        return reopened._conn().execute(
            "SELECT id, session_id FROM jobs WHERE kind = 'created' ORDER BY id"
        ).fetchall()

    def test_reopen_keeps_lowest_open_created_job_per_session(self) -> None:
        self._insert_created_job("s1")
        self._insert_created_job("s1")
        self._insert_created_job("s2")

        self.assertEqual(self._created_rows_after_reopen(), [(1, "s1"), (3, "s2")])

    def test_reopen_drops_open_created_job_behind_claimed_lower_id(self) -> None:
        self.store.enqueue("created", "s1", None, 1_000.0)
        self.store.route_job(self.store.unrouted_jobs()[0].id, ("mini",), 1_000.0)
        self.assertIsNotNone(self.store.claim("mini", True, 1_000.0, 30))
        self._insert_created_job("s1")

        self.assertEqual(self._created_rows_after_reopen(), [(1, "s1")])

    def test_reopen_keeps_claimed_created_job_over_open_lower_id(self) -> None:
        self._insert_created_job("s1")
        self._insert_created_job("s1", claimed_at=1_000.0)

        self.assertEqual(self._created_rows_after_reopen(), [(2, "s1")])

    def test_reopen_keeps_adopted_prompt_and_drops_legacy_duplicate(self) -> None:
        self.store.enqueue("created", "s1", None, 1_000.0)
        self.store.route_job(self.store.unrouted_jobs()[0].id, ("mini",), 1_000.0)
        self.assertIsNotNone(self.store.claim("mini", True, 1_000.0, 30))
        self._insert_created_job("s1")
        self.store.enqueue("prompted", "s1", "act-1", 1_000.0)
        self.store.adopt_prompted(self.store.unrouted_jobs()[0].id, "s1")

        self.assertEqual(self._created_rows_after_reopen(), [(1, "s1"), (3, "s1")])

    def test_preferred_box_claims_immediately(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini", "openclaw"), now=0.0)

        claimed = self.store.claim("mini", True, now=0.0, delay_s=30)

        self.assertIsNotNone(claimed)
        self.assertEqual(claimed.session_id, "s1")

    def test_fallback_box_waits_for_delay(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini", "openclaw"), now=0.0)

        self.assertIsNone(self.store.claim("openclaw", True, now=29.0, delay_s=30))
        self.assertIsNotNone(self.store.claim("openclaw", True, now=30.0, delay_s=30))

    def test_box_not_in_eligible_never_claims(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini",), now=0.0)

        self.assertIsNone(self.store.claim("openclaw", True, now=1000.0, delay_s=30))

    def test_created_jobs_skip_boxes_with_no_created_capacity(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini",), now=0.0)

        self.assertIsNone(self.store.claim("mini", False, now=0.0, delay_s=30))

    def test_prompted_job_routes_to_session_box_only(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        created = self.store.unrouted_jobs()[0]
        self.store.route_job(created.id, ("mini",), now=0.0)
        self.assertIsNotNone(self.store.claim("mini", True, now=0.0, delay_s=30))
        self.store.ack(created.id, "mini", now=0.0)

        self.store.enqueue("prompted", "s1", "act-1", now=1.0)
        prompted_job = self.store.unrouted_jobs()[0]
        self.store.route_job(prompted_job.id, ("mini",), now=1.0)

        self.assertIsNone(self.store.claim("openclaw", True, now=1000.0, delay_s=30))
        prompted = self.store.claim("mini", True, now=1.0, delay_s=30)
        self.assertIsNotNone(prompted)
        self.assertEqual(prompted.activity_id, "act-1")

    def test_stale_claim_is_released_and_session_row_removed(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini",), now=0.0)
        self.assertIsNotNone(self.store.claim("mini", True, now=0.0, delay_s=30))

        self.assertEqual(self.store.release_stale(now=59.0, timeout_s=60), 0)
        self.assertEqual(self.store.release_stale(now=60.0, timeout_s=60), 1)

        self.assertIsNone(self.store.session_box("s1"))
        self.assertIsNotNone(self.store.claim("mini", True, now=60.0, delay_s=30))

    def test_ack_is_idempotent_for_the_claiming_box_only(self) -> None:
        self.store.enqueue("created", "s1", None, now=0.0)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, ("mini",), now=0.0)
        self.assertIsNotNone(self.store.claim("mini", True, now=0.0, delay_s=30))

        self.assertTrue(self.store.ack(job.id, "mini", now=1.0))
        self.assertTrue(self.store.ack(job.id, "mini", now=2.0))
        self.assertFalse(self.store.ack(job.id, "openclaw", now=3.0))
        self.assertEqual(self.store.claimed_box(job.id), "mini")
        self.assertEqual(self.store.release_stale(now=1000.0, timeout_s=60.0), 0)


class HubHttpTest(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = tempfile.TemporaryDirectory()
        root = Path(self._dir.name)
        config_path = root / "projects.json"
        config_path.write_text(json.dumps(PROJECTS))
        credentials_path = root / "hub-credentials.json"
        credentials_path.write_text(json.dumps(CREDENTIALS))
        self.linear = FakeLinear()
        self.clock_value = NOW_MS / 1000
        self.store = store_mod.HubStore(root / "hub.db")
        self.hub = hub_mod.Hub(
            config_mod.load_config(config_path),
            config_mod.load_hub_credentials(credentials_path),
            self.store,
            self.linear,
            clock=lambda: self.clock_value,
        )
        self.public = ThreadingHTTPServer(("127.0.0.1", 0), hub_mod.public_handler(self.hub))
        self.private = ThreadingHTTPServer(("127.0.0.1", 0), hub_mod.private_handler(self.hub))
        for server in (self.public, self.private):
            threading.Thread(target=server.serve_forever, daemon=True).start()

    def tearDown(self) -> None:
        self.public.shutdown()
        self.private.shutdown()
        self.public.server_close()
        self.private.server_close()
        self._dir.cleanup()

    def _get(self, port: int, path: str, token: str) -> tuple[int, bytes]:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("GET", path, headers={"Authorization": f"Bearer {token}"})
        response = conn.getresponse()
        body = response.read()
        conn.close()
        return response.status, body

    def _post(self, port: int, body: bytes, signature: str | None) -> int:
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        headers = {"Content-Type": "application/json"}
        if signature is not None:
            headers["Linear-Signature"] = signature
        conn.request("POST", "/linear/webhook", body=body, headers=headers)
        response = conn.getresponse()
        response.read()
        conn.close()
        return response.status

    def _created_body(self) -> bytes:
        payload = {
            "type": "AgentSessionEvent",
            "action": "created",
            "webhookId": "wh-config",
            "webhookTimestamp": NOW_MS,
            "appUserId": "app-user",
            "agentSession": {"id": "s1"},
        }
        return json.dumps(payload).encode()

    def _sign(self, body: bytes) -> str:
        return hmac.new(b"hook-secret", body, hashlib.sha256).hexdigest()

    def _prompted_body(self, activity_id: str, session_id: str) -> bytes:
        payload = {
            "type": "AgentSessionEvent",
            "action": "prompted",
            "webhookId": "wh-config",
            "webhookTimestamp": int(self.clock_value * 1000),
            "appUserId": "app-user",
            "agentSession": {"id": session_id},
            "agentActivity": {"id": activity_id, "signal": None},
        }
        return json.dumps(payload).encode()

    def _session(self, status: str = "pending", project: str = "dotfiles") -> SimpleNamespace:
        issue = SimpleNamespace(id="issue-1", project_name=project, labels=())
        return SimpleNamespace(app_user_id="app-user", status=status, issue=issue)

    def _open_session(self, session_id: str, box: str) -> None:
        self.store.enqueue("created", session_id, None, now=self.clock_value)
        job = self.store.unrouted_jobs()[0]
        self.store.route_job(job.id, (box,), now=self.clock_value)
        claimed = self.store.claim(box, True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(claimed)
        self.assertTrue(self.store.ack(claimed.id, box, self.clock_value))

    def test_public_listener_sheds_requests_beyond_its_limit(self) -> None:
        port = self.public.server_address[1]
        entered = threading.Semaphore(0)
        release = threading.Event()

        def blocked_webhook(body: bytes, signature: str | None) -> int:
            entered.release()
            release.wait(10)
            return 200

        self.hub.receive_webhook = blocked_webhook
        results: list[int] = []
        workers = [
            threading.Thread(target=lambda: results.append(self._post(port, b"{}", None)))
            for _ in range(16)
        ]
        for worker in workers:
            worker.start()
        for _ in workers:
            self.assertTrue(entered.acquire(timeout=5))
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        conn.putrequest("POST", "/linear/webhook")
        conn.putheader("Content-Length", "10")
        conn.endheaders()
        self.assertEqual(conn.getresponse().status, 503)
        conn.close()
        release.set()
        for worker in workers:
            worker.join(5)
        self.assertEqual(results, [200] * 16)
        self.assertEqual(self._post(port, b"{}", None), 200)

    def test_public_listener_closes_stalled_webhook_body(self) -> None:
        with mock.patch.object(hub_mod, "PUBLIC_TIMEOUT_S", 0.2):
            server = ThreadingHTTPServer(("127.0.0.1", 0), hub_mod.public_handler(self.hub))
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        conn = HTTPConnection("127.0.0.1", server.server_address[1], timeout=5)
        conn.putrequest("POST", "/linear/webhook")
        conn.putheader("Content-Length", "10")
        conn.endheaders()
        with self.assertRaises(RemoteDisconnected):
            conn.getresponse()
        conn.close()

    def test_prompted_job_waits_for_open_created_job_before_adopting(self) -> None:
        self.linear.sessions["s1"] = self._session()
        port = self.public.server_address[1]
        created = self._created_body()
        self.assertEqual(self._post(port, created, self._sign(created)), 200)
        prompted = self._prompted_body("act-w2", "s1")
        self.assertEqual(self._post(port, prompted, self._sign(prompted)), 200)
        self.hub.tick()
        self.assertEqual([job.kind for job in self.store.unrouted_jobs()], ["prompted"])
        claimed = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(claimed)
        self.assertEqual(claimed.kind, "created")
        self.assertTrue(self.store.ack(claimed.id, "mini", self.clock_value))
        self.hub.tick()
        routed = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(routed)
        self.assertEqual(routed.kind, "prompted")

    def test_second_prompted_job_waits_until_adopted_session_is_claimed(self) -> None:
        self.linear.sessions["s1"] = self._session()
        port = self.public.server_address[1]
        first = self._prompted_body("act-w1", "s1")
        second = self._prompted_body("act-w2", "s1")
        self.assertEqual(self._post(port, first, self._sign(first)), 200)
        self.assertEqual(self._post(port, second, self._sign(second)), 200)
        self.hub.tick()
        self.assertEqual([job.kind for job in self.store.unrouted_jobs()], ["prompted"])
        claimed = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(claimed)
        self.assertEqual(claimed.kind, "created")
        self.assertTrue(self.store.ack(claimed.id, "mini", self.clock_value))
        self.hub.tick()
        routed = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(routed)
        self.assertEqual(routed.kind, "prompted")
        self.assertNotEqual(routed.id, claimed.id)

    def test_webhook_waits_for_app_user_when_linear_is_unreachable(self) -> None:
        self.linear.sessions["s1"] = self._session()
        self.linear.viewer_up = False
        port = self.public.server_address[1]
        created = self._created_body()
        self.assertEqual(self._post(port, created, self._sign(created)), 200)
        self.hub.tick()
        self.assertEqual([job.session_id for job in self.store.unrouted_jobs()], ["s1"])
        self.linear.viewer_up = True
        self.clock_value += hub_mod.VIEWER_RETRY_EVERY_S
        self.hub.tick()
        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_watchdog_pings_stop_when_ticks_stall(self) -> None:
        self.assertTrue(self.hub.watchdog_alive())
        self.clock_value += hub_mod.WATCHDOG_STALL_S
        self.assertFalse(self.hub.watchdog_alive())
        self.hub.tick()
        self.assertTrue(self.hub.watchdog_alive())

    def _elicitations(self) -> list[str]:
        return [sid for sid, content in self.linear.activities if content["type"] == "elicitation"]

    def _outage_notices(self) -> list[str]:
        return sorted(sid for sid, content in self.linear.activities if "is offline" in content["body"])

    def test_refused_session_elicits_once_across_catch_ups(self) -> None:
        self.linear.summaries = [
            SimpleNamespace(id="s-ref", status="pending", app_user_id="app-user", created_at=self.clock_value)
        ]
        self.linear.sessions["s-ref"] = self._session(project="unknown")

        self.hub.tick()
        self.clock_value += hub_mod.CATCH_UP_EVERY_S + 1
        self.hub.tick()
        self.clock_value += hub_mod.CATCH_UP_EVERY_S + 1
        self.hub.tick()

        self.assertEqual(self._elicitations(), ["s-ref"])
        self.assertTrue(self.store.is_refused("s-ref"))

    def test_reply_after_fixing_project_routes_one_created_job(self) -> None:
        self.linear.summaries = [
            SimpleNamespace(id="s-ref", status="pending", app_user_id="app-user", created_at=self.clock_value)
        ]
        self.linear.sessions["s-ref"] = self._session(project="unknown")
        self.hub.tick()
        self.clock_value += 1
        self.hub.tick()
        self.linear.sessions["s-ref"] = self._session(project="dotfiles")

        body = self._prompted_body("act-wh-reply", "s-ref")
        self.assertEqual(self._post(self.public.server_address[1], body, self._sign(body)), 200)
        self.hub.tick()

        self.assertFalse(self.store.is_refused("s-ref"))
        job = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(job)
        self.assertEqual(job.kind, "created")
        self.assertEqual(job.session_id, "s-ref")
        self.assertIsNone(self.store.claim("openclaw", True, now=self.clock_value, delay_s=0))

    def test_waiting_poll_returns_promptly_after_prompted_webhook(self) -> None:
        self._open_session("s1", "mini")
        port = self.private.server_address[1]
        outcome: list[tuple[int, bytes, float]] = []

        def poll() -> None:
            status, body = self._get(port, "/jobs?box=mini&wait=25", "mini-token")
            outcome.append((status, body, time.monotonic()))

        poller = threading.Thread(target=poll)
        poller.start()
        body = self._prompted_body("act-wh-wake", "s1")
        started = time.monotonic()
        self.assertEqual(self._post(self.public.server_address[1], body, self._sign(body)), 200)
        self.hub.tick()
        poller.join(timeout=10)

        self.assertFalse(poller.is_alive())
        status, job_body, finished = outcome[0]
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(job_body)["kind"], "prompted")
        self.assertLess(finished - started, 1.0)

    def test_offline_box_notifies_open_sessions_once_per_outage(self) -> None:
        base = self.clock_value
        self._open_session("s1", "mini")
        self._open_session("s2", "mini")
        self.linear.sessions["s1"] = self._session(status="active")
        self.linear.sessions["s2"] = self._session(status="active")
        self.hub.heartbeat("mini")

        self.clock_value = base + 301
        self.hub.tick()
        self.assertEqual(self._outage_notices(), ["s1", "s2"])

        self.clock_value = base + 362
        self.hub.tick()
        self.assertEqual(self._outage_notices(), ["s1", "s2"])

        self.clock_value = base + 400
        self.hub.heartbeat("mini")
        self.clock_value = base + 450
        self.hub.tick()

        self.clock_value = base + 751
        self.hub.tick()
        self.assertEqual(self._outage_notices(), ["s1", "s1", "s2", "s2"])

    def test_unknown_stop_job_is_dropped_without_post(self) -> None:
        self.store.enqueue("stop", "s-gone", None, now=self.clock_value)

        self.hub.tick()

        self.assertEqual(self.linear.activities, [])
        self.assertEqual(self.store.unrouted_jobs(), [])
        self.assertIsNone(self.store.claim("mini", True, now=self.clock_value, delay_s=0))

    def test_repeat_created_job_routes_only_to_the_session_box(self) -> None:
        self.linear.sessions["s1"] = self._session(project="dotfiles")
        self._open_session("s1", "openclaw")
        self.store.enqueue("prompted", "s1", "act-repeat", now=self.clock_value)
        self.store.adopt_prompted(self.store.unrouted_jobs()[0].id, "s1")

        self.hub.tick()

        self.assertIsNone(self.store.claim("mini", True, now=self.clock_value + 3600, delay_s=0))
        job = self.store.claim("openclaw", True, now=self.clock_value, delay_s=0)
        self.assertIsNotNone(job)
        self.assertEqual((job.kind, job.eligible), ("created", ("openclaw",)))

    def test_unknown_prompted_session_routes_once_as_created(self) -> None:
        self.linear.sessions["s-lost"] = self._session(project="dotfiles")
        self.store.enqueue("prompted", "s-lost", None, now=self.clock_value)

        self.hub.tick()
        self.hub.tick()

        queued = [sid for sid, content in self.linear.activities if content["body"].startswith("Queued")]
        self.assertEqual(queued, ["s-lost"])
        self.assertIsNone(self.store.claim("mini", False, now=self.clock_value, delay_s=0))
        job = self.store.claim("mini", True, now=self.clock_value, delay_s=0)
        self.assertIsNotNone(job)
        self.assertEqual(job.kind, "created")

    def test_prompted_job_for_removed_box_posts_error_and_drops(self) -> None:
        self._open_session("s1", "removed")
        self.store.enqueue("prompted", "s1", "act-1", now=self.clock_value)

        self.hub.tick()

        self.assertEqual(
            self.linear.activities,
            [
                (
                    "s1",
                    {
                        "type": "error",
                        "body": "The box that ran this session (removed) is no longer configured."
                        " Assign the issue to the agent again.",
                    },
                )
            ],
        )
        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_created_job_for_removed_box_routes_to_project_boxes(self) -> None:
        self._open_session("s1", "removed")
        self.linear.sessions["s1"] = self._session()
        self.store.enqueue("prompted", "s1", "act-removed", now=self.clock_value)
        self.store.adopt_prompted(self.store.unrouted_jobs()[0].id, "s1")

        self.hub.tick()

        job = self.store.claim("mini", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(job)
        self.assertEqual((job.kind, job.eligible), ("created", ("mini", "openclaw")))

    def test_non_retryable_linear_error_drops_only_that_job(self) -> None:
        self.linear.errors["bad"] = linear_api_mod.LinearError(
            "gone", status=404, retryable=False, body=""
        )
        self.linear.sessions["good"] = self._session()
        self.store.enqueue("created", "bad", None, now=self.clock_value)
        self.store.enqueue("created", "good", None, now=self.clock_value)

        self.hub.tick()

        self.assertEqual(self.store.unrouted_jobs(), [])
        job = self.store.claim("mini", True, now=self.clock_value, delay_s=0)
        self.assertIsNotNone(job)
        self.assertEqual(job.session_id, "good")
        self.assertIsNone(self.store.claim("openclaw", True, now=self.clock_value, delay_s=0))

    def test_retryable_linear_error_waits_for_backoff_before_retrying(self) -> None:
        start = self.clock_value
        self.linear.errors["flaky"] = linear_api_mod.LinearError(
            "unavailable", status=503, retryable=True, body=""
        )
        self.linear.sessions["flaky"] = self._session()
        self.store.enqueue("created", "flaky", None, now=start)

        self.hub.tick()
        self.assertEqual([job.session_id for job in self.store.unrouted_jobs()], ["flaky"])

        del self.linear.errors["flaky"]
        self.clock_value = start + 0.5
        self.hub.tick()
        self.assertEqual([job.session_id for job in self.store.unrouted_jobs()], ["flaky"])

        self.clock_value = start + 1.0
        self.hub.tick()
        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_routing_pass_stops_at_budget_and_routes_the_rest_next_tick(self) -> None:
        def fetch_takes_twenty_seconds() -> None:
            self.clock_value += 20.0

        self.linear.on_fetch = fetch_takes_twenty_seconds
        for session_id in ("s1", "s2", "s3"):
            self.linear.sessions[session_id] = self._session()
            self.store.enqueue("created", session_id, None, now=self.clock_value)

        self.hub.tick()
        self.assertEqual([job.session_id for job in self.store.unrouted_jobs()], ["s3"])

        self.hub.tick()
        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_session_on_same_issue_stays_on_the_box_that_has_it(self) -> None:
        start = self.clock_value
        self.linear.sessions["s1"] = self._session()
        self.store.enqueue("created", "s1", None, now=start)
        self.hub.tick()
        first = self.store.claim("openclaw", True, now=start + 30, delay_s=30)
        self.assertIsNotNone(first)
        self.assertTrue(self.store.ack(first.id, "openclaw", start + 30))

        self.clock_value = start + 61
        self.linear.sessions["s2"] = self._session()
        self.store.enqueue("created", "s2", None, now=self.clock_value)
        self.hub.tick()

        self.assertIsNone(self.store.claim("mini", True, now=self.clock_value, delay_s=30))
        second = self.store.claim("openclaw", True, now=self.clock_value, delay_s=30)
        self.assertIsNotNone(second)
        self.assertEqual((second.session_id, second.eligible), ("s2", ("openclaw",)))

    def test_catch_up_enqueues_missed_pending_session_of_this_app_once(self) -> None:
        self.linear.summaries = [
            SimpleNamespace(id="missed", status="pending", app_user_id="app-user", created_at=self.clock_value),
            SimpleNamespace(
                id="other-app", status="pending", app_user_id="someone-else", created_at=self.clock_value
            ),
            SimpleNamespace(id="done", status="complete", app_user_id="app-user", created_at=self.clock_value),
            SimpleNamespace(
                id="old", status="stale", app_user_id="app-user", created_at=self.clock_value - 25 * 3_600
            ),
        ]
        for session_id in ("missed", "other-app", "done", "old"):
            self.linear.sessions[session_id] = self._session()

        self.hub.tick()
        self.clock_value += hub_mod.CATCH_UP_EVERY_S + 1
        self.hub.tick()

        queued = [sid for sid, content in self.linear.activities if content["body"].startswith("Queued")]
        self.assertEqual(queued, ["missed"])
        self.assertFalse(self.store.has_unacked_job("other-app"))

    def test_catch_up_routes_recently_stale_session_once(self) -> None:
        self.linear.summaries = [
            SimpleNamespace(id="stale-new", status="stale", app_user_id="app-user", created_at=self.clock_value - 120)
        ]
        self.linear.sessions["stale-new"] = self._session(status="stale")

        self.hub.tick()
        self.clock_value += hub_mod.CATCH_UP_EVERY_S + 1
        self.hub.tick()

        queued = [sid for sid, content in self.linear.activities if content["body"].startswith("Queued")]
        self.assertEqual(queued, ["stale-new"])
        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_created_webhook_becomes_job_for_project_boxes(self) -> None:
        self.linear.sessions["s1"] = SimpleNamespace(
            app_user_id="app-user",
            status="pending",
            issue=SimpleNamespace(id="issue-1", project_name="dotfiles", labels=()),
        )
        port = self.public.server_address[1]
        body = self._created_body()

        self.assertEqual(self._post(port, body, self._sign(body)), 200)
        self.hub.tick()
        status, job_body = self._get(self.private.server_address[1], "/jobs?box=mini&wait=0", "mini-token")

        self.assertEqual(status, 200)
        job = json.loads(job_body)
        self.assertEqual(job["kind"], "created")
        self.assertEqual(job["agent_session_id"], "s1")
        self.assertEqual(job["eligible"], ["mini", "openclaw"])

    def test_redelivered_created_webhook_enqueues_one_job(self) -> None:
        port = self.public.server_address[1]
        body = self._created_body()
        signature = self._sign(body)

        self.assertEqual(self._post(port, body, signature), 200)
        self.assertEqual(self._post(port, body, signature), 200)

        self.assertEqual(len(self.store.unrouted_jobs()), 1)

    def test_prompted_events_from_one_webhook_dedupe_by_activity(self) -> None:
        port = self.public.server_address[1]
        first = self._prompted_body("act-a", "s1")
        second = self._prompted_body("act-b", "s1")

        self.assertEqual(self._post(port, first, self._sign(first)), 200)
        self.assertEqual(self._post(port, second, self._sign(second)), 200)
        self.assertEqual(self._post(port, first, self._sign(first)), 200)

        self.assertEqual(len(self.store.unrouted_jobs()), 2)

    def test_created_webhook_after_catch_up_job_starts_one_box(self) -> None:
        self.store.enqueue("created", "s1", None, now=self.clock_value)
        port = self.public.server_address[1]
        body = self._created_body()

        self.assertEqual(self._post(port, body, self._sign(body)), 200)
        for job in self.store.unrouted_jobs():
            self.store.route_job(job.id, ("mini", "openclaw"), now=self.clock_value)

        self.assertIsNotNone(self.store.claim("mini", True, now=self.clock_value, delay_s=0))
        self.assertIsNone(self.store.claim("openclaw", True, now=self.clock_value, delay_s=0))

    def test_created_webhook_after_prune_is_deduped_by_session(self) -> None:
        self._open_session("s1", "mini")
        self.store.prune(self.clock_value + 1)
        port = self.public.server_address[1]
        body = self._created_body()

        self.assertEqual(self._post(port, body, self._sign(body)), 200)

        self.assertEqual(self.store.unrouted_jobs(), [])

    def test_oversized_webhook_body_is_rejected(self) -> None:
        conn = HTTPConnection("127.0.0.1", self.public.server_address[1], timeout=5)
        conn.putrequest("POST", "/linear/webhook")
        conn.putheader("Content-Length", str(256 * 1024 + 1))
        conn.endheaders()
        response = conn.getresponse()
        response.read()
        conn.close()

        self.assertEqual(response.status, 413)

    def test_wrong_token_is_forbidden(self) -> None:
        port = self.private.server_address[1]

        status, _ = self._get(port, "/jobs?box=mini&wait=0", "wrong")

        self.assertEqual(status, 403)

    def test_unknown_box_is_not_found(self) -> None:
        port = self.private.server_address[1]

        status, _ = self._get(port, "/jobs?box=nope&wait=0", "mini-token")

        self.assertEqual(status, 404)

    def test_public_port_has_no_job_routes(self) -> None:
        port = self.public.server_address[1]

        status, _ = self._get(port, "/jobs?box=mini&wait=0", "mini-token")

        self.assertEqual(status, 404)


if __name__ == "__main__":
    unittest.main()
