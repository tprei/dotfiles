import json
import re
import stat
import sys
import tempfile
import threading
import unittest
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"))

from linear_agents import linear_api

GRAPHQL_PATH = "/graphql"
TOKEN_PATH = "/oauth/token"
OPERATION = re.compile(r"(?:query|mutation) (\w+)")
CREATED = "2026-12-18T10:00:00.000Z"
ISSUE_URL = "https://linear.app/acme/issue/ENG-1"


def history_entry(
    *,
    updated: bool | None,
    editors: list[dict[str, str]] | None,
    actor: str | None = None,
    bot: str | None = None,
) -> dict[str, object]:
    return {
        "updatedDescription": updated,
        "actor": None if actor is None else {"id": actor},
        "botActor": None if bot is None else {"id": bot},
        "descriptionUpdatedBy": editors,
    }


def history_page(nodes: list[dict[str, object]], *, has_next: bool, cursor: str | None = None) -> dict[str, object]:
    return {"nodes": nodes, "pageInfo": {"hasNextPage": has_next, "endCursor": cursor}}


@dataclass(frozen=True)
class Request:
    method: str
    path: str
    headers: Mapping[str, str]
    body: bytes


@dataclass(frozen=True)
class Reply:
    status: int
    body: bytes = b""
    headers: Mapping[str, str] = field(default_factory=dict)


def session_reply(history: Mapping[str, object]) -> Reply:
    return data_reply(
        {
            "agentSession": {
                "id": "s-1",
                "status": "active",
                "creator": {"id": "u-1"},
                "appUser": {"id": "app-1"},
                "sourceComment": None,
                "issue": {
                    "id": "i-1",
                    "identifier": "ENG-1",
                    "title": "Fix",
                    "description": None,
                    "url": ISSUE_URL,
                    "team": {"id": "t-1"},
                    "project": None,
                    "labels": {"nodes": []},
                    "state": {"type": "started"},
                    "creator": {"id": "u-1"},
                    "history": history,
                },
            }
        }
    )


@dataclass
class ServerState:
    responder: Callable[[Request], Reply]
    requests: list[Request] = field(default_factory=list)
    connections: int = 0


def graphql_payload(request: Request) -> dict[str, object]:
    payload: object = json.loads(request.body)
    if not isinstance(payload, dict):
        raise TypeError("GraphQL body is not an object")
    return payload


def variables_of(request: Request) -> object:
    return graphql_payload(request)["variables"]


def request_key(request: Request) -> str:
    if request.path == TOKEN_PATH:
        return "token"
    if request.path == GRAPHQL_PATH:
        query = graphql_payload(request)["query"]
        if not isinstance(query, str):
            raise TypeError("GraphQL query is not a string")
        match = OPERATION.search(query)
        if match is None:
            raise TypeError("GraphQL query has no operation name")
        return match.group(1)
    return f"{request.method} {request.path}"


@dataclass
class Router:
    scripted: dict[str, list[Reply]] = field(default_factory=dict)

    def script(self, key: str, *replies: Reply) -> None:
        self.scripted.setdefault(key, []).extend(replies)

    def __call__(self, request: Request) -> Reply:
        key = request_key(request)
        queue = self.scripted.get(key, [])
        if not queue:
            return Reply(500, f"unscripted {key}".encode())
        return queue.pop(0)


def make_handler(state: ServerState) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def setup(self) -> None:
            super().setup()
            state.connections += 1

        def do_GET(self) -> None:
            self._serve()

        def do_POST(self) -> None:
            self._serve()

        def do_PUT(self) -> None:
            self._serve()

        def log_message(self, format: str, *args: object) -> None:
            pass

        def _serve(self) -> None:
            length = int(self.headers.get("Content-Length", "0"))
            request = Request(self.command, self.path, dict(self.headers.items()), self.rfile.read(length))
            state.requests.append(request)
            reply = state.responder(request)
            self.send_response(reply.status)
            for key, value in reply.headers.items():
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(reply.body)))
            self.end_headers()
            self.wfile.write(reply.body)

    return Handler


class FakeServer:
    def __init__(self, responder: Callable[[Request], Reply]) -> None:
        self.state = ServerState(responder=responder)
        self._server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(self.state))
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base(self) -> str:
        return f"http://127.0.0.1:{self._server.server_port}"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join()


@dataclass
class FakeClock:
    now: float = 0.0

    def __call__(self) -> float:
        return self.now


@dataclass
class Sleeps:
    calls: list[float] = field(default_factory=list)
    clock: FakeClock | None = None

    def __call__(self, seconds: float) -> None:
        self.calls.append(seconds)
        if self.clock is not None:
            self.clock.now += seconds


def json_reply(payload: object, status: int = 200) -> Reply:
    return Reply(status, json.dumps(payload).encode(), {"Content-Type": "application/json"})


def data_reply(data: object) -> Reply:
    return json_reply({"data": data})


def token_reply(token: str) -> Reply:
    return json_reply({"access_token": token, "expires_in": 2592000})


def viewer_reply() -> Reply:
    return data_reply({"viewer": {"id": "u-1", "organization": {"id": "org-1"}}})


def issue_state_reply(state_type: str) -> Reply:
    return data_reply({"issue": {"state": {"type": state_type}}})


def activity_node(
    activity_id: str, typename: str, body: str | None, created_at: str = CREATED
) -> dict[str, object]:
    content: dict[str, object] = {"__typename": typename}
    if body is not None:
        content["body"] = body
    return {
        "id": activity_id,
        "createdAt": created_at,
        "signal": None,
        "promptAuthor": None,
        "content": content,
    }


class LinearClientTest(unittest.TestCase):
    def setUp(self) -> None:
        self.router = Router()
        self.server = FakeServer(self.router)
        self.addCleanup(self.server.close)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state_dir = Path(tmp.name)
        self.clock = FakeClock()
        self.sleeps = Sleeps()

    def make_client(self, sleep: Callable[[float], None] | None = None) -> linear_api.LinearClient:
        client = linear_api.LinearClient(
            client_id="client-id",
            client_secret="client-secret",
            state_dir=self.state_dir,
            api_url=f"{self.server.base}{GRAPHQL_PATH}",
            token_url=f"{self.server.base}{TOKEN_PATH}",
            clock=self.clock,
            sleep=self.sleeps if sleep is None else sleep,
            jitter=lambda: 1.0,
        )
        self.addCleanup(client.close)
        return client

    def requests_for(self, key: str) -> list[Request]:
        return [request for request in self.server.state.requests if request_key(request) == key]

    def authorizations(self, key: str) -> list[str]:
        return [request.headers["Authorization"] for request in self.requests_for(key)]

    def test_token_is_minted_once_and_reused_from_state_dir(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", viewer_reply(), viewer_reply())

        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))
        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))

        self.assertEqual(len(self.requests_for("token")), 1)
        self.assertEqual(self.authorizations("Viewer"), ["Bearer tok-1", "Bearer tok-1"])
        mode = stat.S_IMODE((self.state_dir / "token.json").stat().st_mode)
        self.assertEqual(mode, 0o600)

    def test_token_is_renewed_within_a_day_of_expiry(self) -> None:
        self.router.script("token", token_reply("tok-1"), token_reply("tok-2"))
        self.router.script("Viewer", viewer_reply(), viewer_reply())
        client = self.make_client()

        client.viewer()
        self.clock.now = 2592000 - 86400 + 1
        client.viewer()

        self.assertEqual(len(self.requests_for("token")), 2)
        self.assertEqual(self.authorizations("Viewer"), ["Bearer tok-1", "Bearer tok-2"])

    def test_unauthorized_remints_once_and_retries(self) -> None:
        self.router.script("token", token_reply("tok-1"), token_reply("tok-2"))
        self.router.script("Viewer", Reply(401), viewer_reply())

        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))

        self.assertEqual(len(self.requests_for("token")), 2)
        self.assertEqual(self.authorizations("Viewer"), ["Bearer tok-1", "Bearer tok-2"])

    def test_rate_limit_honours_retry_after_then_succeeds(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", Reply(429, headers={"Retry-After": "2"}), viewer_reply())

        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))

        self.assertEqual(self.sleeps.calls, [2.0])
        self.assertEqual(len(self.requests_for("Viewer")), 2)

    def test_server_errors_back_off_exponentially_then_succeed(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", Reply(500), Reply(500), viewer_reply())

        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))

        self.assertEqual(self.sleeps.calls, [2.0, 4.0])
        self.assertEqual(len(self.requests_for("Viewer")), 3)

    def test_retry_after_is_capped_at_sixty_seconds(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", Reply(429, headers={"Retry-After": "3600"}), viewer_reply())

        self.assertEqual(self.make_client().viewer(), ("u-1", "org-1"))

        self.assertEqual(self.sleeps.calls, [60.0])

    def test_retries_stop_once_the_retry_budget_is_spent(self) -> None:
        self.sleeps.clock = self.clock
        self.router.script("token", token_reply("tok-1"))
        rate_limited = Reply(429, headers={"Retry-After": "60"})
        self.router.script("Viewer", rate_limited, rate_limited, rate_limited, rate_limited)

        with self.assertRaises(linear_api.LinearError) as raised:
            self.make_client().viewer()

        self.assertEqual(self.sleeps.calls, [60.0, 60.0, 60.0])
        self.assertEqual(len(self.requests_for("Viewer")), 4)
        self.assertTrue(raised.exception.retryable)

    def test_backoff_does_not_hold_the_connection_lock(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", Reply(500), viewer_reply(), viewer_reply())
        results: list[tuple[str, str]] = []
        still_running: list[bool] = []

        def run_another_call_during_backoff(seconds: float) -> None:
            other = threading.Thread(target=lambda: results.append(client.viewer()))
            other.start()
            other.join(timeout=10)
            still_running.append(other.is_alive())

        client = self.make_client(sleep=run_another_call_during_backoff)

        self.assertEqual(client.viewer(), ("u-1", "org-1"))
        self.assertEqual(still_running, [False])
        self.assertEqual(results, [("u-1", "org-1")])

    def test_graphql_error_raises_without_retry(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", json_reply({"errors": [{"message": "Forbidden"}]}))

        with self.assertRaises(linear_api.LinearError) as context:
            self.make_client().viewer()

        self.assertFalse(context.exception.retryable)
        self.assertIn("Forbidden", context.exception.body)
        self.assertEqual(self.sleeps.calls, [])
        self.assertEqual(len(self.requests_for("Viewer")), 1)

    def test_fetch_session_decodes_present_fields(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            data_reply(
                {
                    "agentSession": {
                        "id": "s-1",
                        "status": "active",
                        "creator": {"id": "u-1"},
                        "appUser": {"id": "app-1"},
                        "sourceComment": {"body": "please fix", "user": {"id": "u-4"}},
                        "issue": {
                            "id": "i-1",
                            "identifier": "ENG-1",
                            "title": "Fix",
                            "description": "details",
                            "url": ISSUE_URL,
                            "team": {"id": "t-1"},
                            "project": {"name": "Core"},
                            "labels": {"nodes": [{"name": "bug"}, {"name": "agent"}]},
                            "state": {"type": "started"},
                            "creator": {"id": "u-2"},
                            "history": {
                                "nodes": [
                                    {"descriptionUpdatedBy": [{"id": "u-1"}, {"id": "u-3"}]},
                                    {"descriptionUpdatedBy": None},
                                    {"descriptionUpdatedBy": [{"id": "u-1"}]},
                                ],
                                "pageInfo": {"hasNextPage": False, "endCursor": None},
                            },
                        },
                    }
                }
            ),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(
            session,
            linear_api.SessionInfo(
                id="s-1",
                status="active",
                creator_id="u-1",
                app_user_id="app-1",
                issue=linear_api.IssueInfo(
                    id="i-1",
                    identifier="ENG-1",
                    title="Fix",
                    description="details",
                    url=ISSUE_URL,
                    team_id="t-1",
                    project_name="Core",
                    labels=("bug", "agent"),
                    state_type="started",
                ),
                source_comment_body="please fix",
                issue_creator_id="u-2",
                description_editor_ids=("u-1", "u-3"),
                source_comment_author_id="u-4",
                description_edits_attributed=True,
            ),
        )

    def test_fetch_session_decodes_null_creator_issue_and_project(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            data_reply(
                {
                    "agentSession": {
                        "id": "s-2",
                        "status": "pending",
                        "creator": None,
                        "appUser": {"id": "app-1"},
                        "sourceComment": None,
                        "issue": None,
                    }
                }
            ),
            data_reply(
                {
                    "agentSession": {
                        "id": "s-3",
                        "status": "active",
                        "creator": None,
                        "appUser": {"id": "app-1"},
                        "sourceComment": None,
                        "issue": {
                            "id": "i-2",
                            "identifier": "ENG-2",
                            "title": "Chore",
                            "description": None,
                            "url": "https://linear.app/acme/issue/ENG-2",
                            "team": {"id": "t-1"},
                            "project": None,
                            "labels": {"nodes": []},
                            "state": {"type": "backlog"},
                            "creator": None,
                            "history": {
                                "nodes": [],
                                "pageInfo": {"hasNextPage": False, "endCursor": None},
                            },
                        },
                    }
                }
            ),
        )
        client = self.make_client()

        self.assertEqual(
            client.fetch_session("s-2"),
            linear_api.SessionInfo(
                id="s-2",
                status="pending",
                creator_id=None,
                app_user_id="app-1",
                issue=None,
                source_comment_body=None,
                issue_creator_id=None,
                description_editor_ids=(),
                source_comment_author_id=None,
                description_edits_attributed=True,
            ),
        )
        self.assertEqual(
            client.fetch_session("s-3"),
            linear_api.SessionInfo(
                id="s-3",
                status="active",
                creator_id=None,
                app_user_id="app-1",
                issue=linear_api.IssueInfo(
                    id="i-2",
                    identifier="ENG-2",
                    title="Chore",
                    description=None,
                    url="https://linear.app/acme/issue/ENG-2",
                    team_id="t-1",
                    project_name=None,
                    labels=(),
                    state_type="backlog",
                ),
                source_comment_body=None,
                issue_creator_id=None,
                description_editor_ids=(),
                source_comment_author_id=None,
                description_edits_attributed=True,
            ),
        )

    def test_fetch_session_reads_later_history_pages(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            session_reply(
                history_page(
                    [history_entry(updated=True, editors=[{"id": "u-1"}])],
                    has_next=True,
                    cursor="cursor-1",
                )
            ),
        )
        self.router.script(
            "IssueHistory",
            data_reply(
                {
                    "issue": {
                        "history": history_page(
                            [history_entry(updated=True, editors=[{"id": "u-9"}])],
                            has_next=False,
                        )
                    }
                }
            ),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(session.description_editor_ids, ("u-1", "u-9"))
        self.assertTrue(session.description_edits_attributed)
        self.assertEqual(
            [variables_of(request) for request in self.requests_for("IssueHistory")],
            [{"id": "i-1", "after": "cursor-1"}],
        )

    def test_description_edit_by_actor_is_attributed_to_the_actor(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            session_reply(
                history_page([history_entry(updated=True, editors=None, actor="user-9")], has_next=False)
            ),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(session.description_editor_ids, ("user-9",))
        self.assertTrue(session.description_edits_attributed)

    def test_bot_only_description_edit_is_not_attributed(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            session_reply(history_page([history_entry(updated=True, editors=[], bot="bot-1")], has_next=False)),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(session.description_editor_ids, ())
        self.assertFalse(session.description_edits_attributed)

    def test_history_reads_at_most_twenty_pages(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("AgentSession", session_reply(history_page([], has_next=True, cursor="cursor-1")))
        self.router.script(
            "IssueHistory",
            *(
                data_reply({"issue": {"history": history_page([], has_next=True, cursor=f"cursor-{page}")}})
                for page in range(2, 21)
            ),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(len(self.requests_for("AgentSession")), 1)
        self.assertEqual(len(self.requests_for("IssueHistory")), 19)
        self.assertFalse(session.description_edits_attributed)

    def test_history_entry_without_description_update_keeps_attribution(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSession",
            session_reply(history_page([history_entry(updated=None, editors=[])], has_next=False)),
        )

        session = self.make_client().fetch_session("s-1")

        self.assertEqual(session.description_editor_ids, ())
        self.assertTrue(session.description_edits_attributed)

    def test_fetch_activity_decodes_prompt_author(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentActivity",
            data_reply(
                {
                    "agentActivity": {
                        "id": "a-9",
                        "createdAt": CREATED,
                        "signal": None,
                        "agentSession": {"id": "s-1"},
                        "promptAuthor": {"id": "u-2"},
                        "content": {"__typename": "AgentActivityPromptContent", "body": "hello"},
                    }
                }
            ),
        )

        activity = self.make_client().fetch_activity("a-9")

        self.assertEqual(
            activity,
            linear_api.ActivityInfo(
                id="a-9",
                session_id="s-1",
                prompt_author_id="u-2",
                signal=None,
                kind="prompt",
                body="hello",
                created_at=CREATED,
            ),
        )

    def test_recent_activities_returns_newest_first_by_created_at(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSessionActivities",
            data_reply(
                {
                    "agentSession": {
                        "activities": {
                            "nodes": [
                                activity_node(
                                    "a-2", "AgentActivityThoughtContent", "middle", "2026-12-18T10:00:00.250Z"
                                ),
                                activity_node(
                                    "a-3", "AgentActivityActionContent", None, "2026-12-18T10:00:01.000Z"
                                ),
                                activity_node(
                                    "a-1", "AgentActivityPromptContent", "oldest", "2026-12-18T10:00:00Z"
                                ),
                            ]
                        }
                    }
                }
            ),
        )

        activities = self.make_client().recent_activities("s-1", 3)

        self.assertEqual(
            activities,
            [
                linear_api.ActivityInfo(
                    id="a-3",
                    session_id="s-1",
                    prompt_author_id=None,
                    signal=None,
                    kind="action",
                    body=None,
                    created_at="2026-12-18T10:00:01.000Z",
                ),
                linear_api.ActivityInfo(
                    id="a-2",
                    session_id="s-1",
                    prompt_author_id=None,
                    signal=None,
                    kind="thought",
                    body="middle",
                    created_at="2026-12-18T10:00:00.250Z",
                ),
                linear_api.ActivityInfo(
                    id="a-1",
                    session_id="s-1",
                    prompt_author_id=None,
                    signal=None,
                    kind="prompt",
                    body="oldest",
                    created_at="2026-12-18T10:00:00Z",
                ),
            ],
        )
        self.assertEqual(variables_of(self.requests_for("AgentSessionActivities")[0]), {"id": "s-1", "first": 3})

    def test_list_sessions_decodes_created_at_as_epoch_seconds(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "AgentSessions",
            data_reply(
                {
                    "agentSessions": {
                        "nodes": [
                            {
                                "id": "s-1",
                                "status": "stale",
                                "appUser": {"id": "app-1"},
                                "createdAt": "2026-12-18T10:00:00.250Z",
                            }
                        ]
                    }
                }
            ),
        )

        sessions = self.make_client().list_sessions(50)

        self.assertEqual(
            sessions,
            [linear_api.SessionSummary(id="s-1", status="stale", app_user_id="app-1", created_at=1797588000.25)],
        )

    def test_upload_puts_bytes_with_returned_headers_and_returns_asset_url(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "FileUpload",
            data_reply(
                {
                    "fileUpload": {
                        "success": True,
                        "uploadFile": {
                            "uploadUrl": f"{self.server.base}/put/asset",
                            "assetUrl": "https://uploads.linear.app/asset",
                            "contentType": "image/png",
                            "headers": [{"key": "x-amz-acl", "value": "private"}],
                        },
                    }
                }
            ),
        )
        self.router.script("PUT /put/asset", Reply(200))

        asset_url = self.make_client().upload("shot.png", "image/png", b"PNGDATA")

        self.assertEqual(asset_url, "https://uploads.linear.app/asset")
        self.assertEqual(
            variables_of(self.requests_for("FileUpload")[0]),
            {"contentType": "image/png", "filename": "shot.png", "size": 7},
        )
        [put] = self.requests_for("PUT /put/asset")
        self.assertEqual(put.body, b"PNGDATA")
        self.assertEqual(put.headers["Content-Type"], "image/png")
        self.assertEqual(put.headers["x-amz-acl"], "private")
        self.assertEqual(put.headers["Cache-Control"], "public, max-age=31536000")

    def test_download_over_max_bytes_raises_and_leaves_no_file(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("GET /files/a.bin", Reply(200, b"0123456789A"))
        dest = self.state_dir / "a.bin"

        with self.assertRaises(linear_api.LinearError):
            self.make_client().download(f"{self.server.base}/files/a.bin", dest, 10)

        self.assertFalse(dest.exists())

    def test_download_writes_file_with_mode_0640(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("GET /files/a.bin", Reply(200, b"0123456789A"))
        dest = self.state_dir / "a.bin"

        written = self.make_client().download(f"{self.server.base}/files/a.bin", dest, 11)

        self.assertEqual(written, 11)
        self.assertEqual(dest.read_bytes(), b"0123456789A")
        self.assertEqual(stat.S_IMODE(dest.stat().st_mode), 0o640)

    def test_download_refuses_foreign_hosts_without_sending_a_request(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        client = self.make_client()
        dest = self.state_dir / "a.bin"
        localhost_url = self.server.base.replace("127.0.0.1", "localhost") + "/files/a.bin"
        foreign_urls = [localhost_url, "https://evil.example/files/a.bin", "http://uploads.linear.app/files/a.bin"]

        for url in foreign_urls:
            with self.subTest(url=url), self.assertRaises(linear_api.LinearError) as context:
                client.download(url, dest, 100)
            self.assertFalse(context.exception.retryable)

        self.assertEqual(self.server.state.requests, [])
        self.assertFalse(dest.exists())

    def test_persistent_connection_is_reused_across_requests(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("Viewer", viewer_reply(), viewer_reply(), viewer_reply())
        client = self.make_client()

        client.viewer()
        connections = self.server.state.connections
        client.viewer()
        client.viewer()

        self.assertEqual(self.server.state.connections, connections)
        self.assertEqual(len(self.requests_for("Viewer")), 3)

    def test_set_issue_state_caches_team_states_and_rejects_unknown_names(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script(
            "IssueState",
            issue_state_reply("started"),
            issue_state_reply("started"),
            issue_state_reply("started"),
        )
        self.router.script(
            "WorkflowStates",
            data_reply({"workflowStates": {"nodes": [{"id": "st-1", "name": "Done"}]}}),
        )
        self.router.script("IssueUpdate", data_reply({"issueUpdate": {"success": True}}), data_reply({"issueUpdate": {"success": True}}))
        client = self.make_client()

        client.set_issue_state("i-1", "t-1", "Done")
        client.set_issue_state("i-1", "t-1", "Done")

        self.assertEqual(len(self.requests_for("WorkflowStates")), 1)
        self.assertEqual(
            [variables_of(request) for request in self.requests_for("IssueUpdate")],
            [{"id": "i-1", "input": {"stateId": "st-1"}}, {"id": "i-1", "input": {"stateId": "st-1"}}],
        )
        with self.assertRaises(linear_api.LinearError) as context:
            client.set_issue_state("i-1", "t-1", "Nope")
        self.assertFalse(context.exception.retryable)

    def test_set_issue_state_leaves_completed_issue_alone(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("IssueState", issue_state_reply("completed"))
        client = self.make_client()

        client.set_issue_state("i-1", "t-1", "In Review")

        self.assertEqual(
            [request_key(request) for request in self.server.state.requests],
            ["token", "IssueState"],
        )
        self.assertEqual([variables_of(request) for request in self.requests_for("IssueState")], [{"id": "i-1"}])

    def test_set_issue_state_updates_started_issue(self) -> None:
        self.router.script("token", token_reply("tok-1"))
        self.router.script("IssueState", issue_state_reply("started"))
        self.router.script(
            "WorkflowStates",
            data_reply({"workflowStates": {"nodes": [{"id": "st-2", "name": "In Review"}]}}),
        )
        self.router.script("IssueUpdate", data_reply({"issueUpdate": {"success": True}}))
        client = self.make_client()

        client.set_issue_state("i-1", "t-1", "In Review")

        self.assertEqual(
            [request_key(request) for request in self.server.state.requests],
            ["token", "IssueState", "WorkflowStates", "IssueUpdate"],
        )
        self.assertEqual(
            [variables_of(request) for request in self.requests_for("IssueUpdate")],
            [{"id": "i-1", "input": {"stateId": "st-2"}}],
        )


if __name__ == "__main__":
    unittest.main()
