import json
import os
import random
import threading
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from datetime import datetime
from http.client import HTTPConnection, HTTPException, HTTPResponse, HTTPSConnection
from pathlib import Path
from urllib.parse import urlencode, urlsplit, urlunsplit

API_URL = "https://api.linear.app/graphql"
TOKEN_URL = "https://api.linear.app/oauth/token"
SCOPE = "read,write,app:assignable,app:mentionable"
MAX_ATTEMPTS = 6
MAX_BACKOFF_SECONDS = 60
RETRY_BUDGET_SECONDS = 180
RENEW_BEFORE_SECONDS = 86400
TIMEOUT_SECONDS = 60
UPLOADS_HOST = "uploads.linear.app"
CHUNK_BYTES = 65536
HISTORY_MAX_PAGES = 20
CACHE_CONTROL = "public, max-age=31536000"
FORM_HEADERS: Mapping[str, str] = {"Content-Type": "application/x-www-form-urlencoded"}
CLOSED_STATE_TYPES = frozenset({"completed", "canceled", "duplicate"})

VIEWER_QUERY = """
query Viewer {
  viewer { id organization { id } }
}
"""

ACTIVITY_CREATE_MUTATION = """
mutation AgentActivityCreate($input: AgentActivityCreateInput!) {
  agentActivityCreate(input: $input) { success }
}
"""

SESSION_URLS_MUTATION = """
mutation AgentSessionAddUrls($id: String!, $input: AgentSessionUpdateInput!) {
  agentSessionUpdate(id: $id, input: $input) { success }
}
"""

WORKFLOW_STATES_QUERY = """
query WorkflowStates($filter: WorkflowStateFilter) {
  workflowStates(filter: $filter, first: 250) { nodes { id name } }
}
"""

ISSUE_STATE_QUERY = """
query IssueState($id: String!) {
  issue(id: $id) { state { type } }
}
"""

ISSUE_UPDATE_MUTATION = """
mutation IssueUpdate($id: String!, $input: IssueUpdateInput!) {
  issueUpdate(id: $id, input: $input) { success }
}
"""

ISSUE_UNARCHIVE_MUTATION = """
mutation IssueUnarchive($id: String!) {
  issueUnarchive(id: $id) { success }
}
"""

FILE_UPLOAD_MUTATION = """
mutation FileUpload($contentType: String!, $filename: String!, $size: Int!) {
  fileUpload(contentType: $contentType, filename: $filename, size: $size) {
    success
    uploadFile { uploadUrl assetUrl contentType headers { key value } }
  }
}
"""

HISTORY_FRAGMENT = """
fragment HistoryFields on IssueHistoryConnection {
  nodes { updatedDescription actor { id } botActor { id } descriptionUpdatedBy { id } }
  pageInfo { hasNextPage endCursor }
}
"""

SESSION_QUERY = HISTORY_FRAGMENT + """
query AgentSession($id: String!) {
  agentSession(id: $id) {
    id
    status
    creator { id }
    appUser { id }
    sourceComment { body user { id } }
    issue {
      id
      identifier
      title
      description
      url
      team { id }
      project { name }
      labels { nodes { name } }
      state { type }
      creator { id }
      history(first: 50) { ...HistoryFields }
    }
  }
}
"""

ISSUE_HISTORY_QUERY = HISTORY_FRAGMENT + """
query IssueHistory($id: String!, $after: String!) {
  issue(id: $id) { history(first: 50, after: $after) { ...HistoryFields } }
}
"""

SESSIONS_QUERY = """
query AgentSessions($first: Int!) {
  agentSessions(first: $first) { nodes { id status appUser { id } createdAt } }
}
"""

ACTIVITY_FRAGMENT = """
fragment ActivityFields on AgentActivity {
  id
  createdAt
  signal
  promptAuthor { id }
  content {
    __typename
    ... on AgentActivityPromptContent { body }
    ... on AgentActivityThoughtContent { body }
    ... on AgentActivityResponseContent { body }
    ... on AgentActivityElicitationContent { body }
    ... on AgentActivityErrorContent { body }
  }
}
"""

ACTIVITY_QUERY = ACTIVITY_FRAGMENT + """
query AgentActivity($id: String!) {
  agentActivity(id: $id) { ...ActivityFields agentSession { id } }
}
"""

SESSION_ACTIVITIES_QUERY = ACTIVITY_FRAGMENT + """
query AgentSessionActivities($id: String!, $first: Int!) {
  agentSession(id: $id) { activities(first: $first) { nodes { ...ActivityFields } } }
}
"""


class LinearError(Exception):
    def __init__(self, message: str, *, status: int | None, retryable: bool, body: str) -> None:
        super().__init__(message)
        self.status = status
        self.retryable = retryable
        self.body = body


class _TransientError(LinearError):
    def __init__(self, message: str, *, status: int | None, body: str, retry_after: str | None) -> None:
        super().__init__(message, status=status, retryable=True, body=body)
        self.retry_after = retry_after


@dataclass(frozen=True)
class IssueInfo:
    id: str
    identifier: str
    title: str
    description: str | None
    url: str
    team_id: str
    project_name: str | None
    labels: tuple[str, ...]
    state_type: str


@dataclass(frozen=True)
class SessionInfo:
    id: str
    status: str
    creator_id: str | None
    app_user_id: str
    issue: IssueInfo | None
    source_comment_body: str | None
    issue_creator_id: str | None
    description_editor_ids: tuple[str, ...]
    source_comment_author_id: str | None
    description_edits_attributed: bool


@dataclass(frozen=True)
class ActivityInfo:
    id: str
    session_id: str
    prompt_author_id: str | None
    signal: str | None
    kind: str
    body: str | None
    created_at: str


@dataclass(frozen=True)
class SessionSummary:
    id: str
    status: str
    app_user_id: str
    created_at: float


@dataclass(frozen=True)
class _Token:
    access_token: str
    expires_at: float


@dataclass(frozen=True)
class _Reply:
    status: int
    retry_after: str | None
    body: bytes


class LinearClient:
    def __init__(
        self,
        *,
        client_id: str,
        client_secret: str,
        state_dir: Path,
        api_url: str = API_URL,
        token_url: str = TOKEN_URL,
        clock: Callable[[], float] = time.time,
        sleep: Callable[[float], None] = time.sleep,
        jitter: Callable[[], float] = random.random,
    ) -> None:
        self._client_id = client_id
        self._client_secret = client_secret
        self._api_url = api_url
        self._api_path = _target(api_url)
        self._token_url = token_url
        self._token_path = state_dir / "token.json"
        self._clock = clock
        self._sleep = sleep
        self._jitter = jitter
        self._lock = threading.Lock()
        self._conn: HTTPConnection | None = None
        self._token: _Token | None = None
        self._states: dict[str, dict[str, str]] = {}
        state_dir.mkdir(parents=True, exist_ok=True)

    def graphql(self, query: str, variables: Mapping[str, object]) -> Mapping[str, object]:
        payload = _encode({"query": query, "variables": dict(variables)})
        started = self._clock()
        attempt = 1
        while True:
            try:
                with self._lock:
                    return self._execute(payload)
            except _TransientError as error:
                if attempt == MAX_ATTEMPTS:
                    raise
                delay = self._backoff_delay(attempt, error.retry_after)
                if self._clock() - started + delay > RETRY_BUDGET_SECONDS:
                    raise
                self._sleep(delay)
                attempt += 1

    def viewer(self) -> tuple[str, str]:
        viewer = _object(self.graphql(VIEWER_QUERY, {}), "viewer")
        return _string(viewer, "id"), _child_string(viewer, "organization", "id")

    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None:
        data = self.graphql(
            ACTIVITY_CREATE_MUTATION,
            {"input": {"agentSessionId": session_id, "content": dict(content)}},
        )
        _require_success(_object(data, "agentActivityCreate"), "agentActivityCreate")

    def add_session_urls(self, session_id: str, urls: Sequence[tuple[str, str]]) -> None:
        added = [{"label": label, "url": url} for label, url in urls]
        data = self.graphql(SESSION_URLS_MUTATION, {"id": session_id, "input": {"addedExternalUrls": added}})
        _require_success(_object(data, "agentSessionUpdate"), "agentSessionUpdate")

    def set_issue_state(self, issue_id: str, team_id: str, state_name: str) -> None:
        issue = _object(self.graphql(ISSUE_STATE_QUERY, {"id": issue_id}), "issue")
        if _child_string(issue, "state", "type") in CLOSED_STATE_TYPES:
            return
        state_id = self._state_id(team_id, state_name)
        data = self.graphql(ISSUE_UPDATE_MUTATION, {"id": issue_id, "input": {"stateId": state_id}})
        _require_success(_object(data, "issueUpdate"), "issueUpdate")

    def unarchive_issue(self, issue_id: str) -> None:
        data = self.graphql(ISSUE_UNARCHIVE_MUTATION, {"id": issue_id})
        _require_success(_object(data, "issueUnarchive"), "issueUnarchive")

    def fetch_session(self, session_id: str) -> SessionInfo:
        data = _object(self.graphql(SESSION_QUERY, {"id": session_id}), "agentSession")
        issue = _optional_object(data, "issue")
        if issue is None:
            return _session(data, (), True)
        history, complete = self._issue_history(_string(issue, "id"), _object(issue, "history"))
        editor_ids, attributed = _description_editors(history)
        return _session(data, editor_ids, complete and attributed)

    def _issue_history(self, issue_id: str, first: Mapping[str, object]) -> tuple[list[Mapping[str, object]], bool]:
        entries: list[Mapping[str, object]] = []
        page = first
        pages = 1
        while True:
            entries.extend(_objects(page, "nodes"))
            page_info = _object(page, "pageInfo")
            if not _bool(page_info, "hasNextPage"):
                return entries, True
            if pages == HISTORY_MAX_PAGES:
                return entries, False
            cursor = _string(page_info, "endCursor")
            data = self.graphql(ISSUE_HISTORY_QUERY, {"id": issue_id, "after": cursor})
            page = _object(_object(data, "issue"), "history")
            pages += 1

    def fetch_activity(self, activity_id: str) -> ActivityInfo:
        node = _object(self.graphql(ACTIVITY_QUERY, {"id": activity_id}), "agentActivity")
        return _activity(node, _child_string(node, "agentSession", "id"))

    def recent_activities(self, session_id: str, limit: int) -> list[ActivityInfo]:
        data = self.graphql(SESSION_ACTIVITIES_QUERY, {"id": session_id, "first": limit})
        connection = _object(_object(data, "agentSession"), "activities")
        activities = [_activity(node, session_id) for node in _objects(connection, "nodes")]
        return sorted(activities, key=lambda activity: datetime.fromisoformat(activity.created_at), reverse=True)

    def list_sessions(self, limit: int = 50) -> list[SessionSummary]:
        data = self.graphql(SESSIONS_QUERY, {"first": limit})
        return [
            SessionSummary(
                id=_string(node, "id"),
                status=_string(node, "status"),
                app_user_id=_child_string(node, "appUser", "id"),
                created_at=datetime.fromisoformat(_timestamp(node, "createdAt")).timestamp(),
            )
            for node in _objects(_object(data, "agentSessions"), "nodes")
        ]

    def upload(self, filename: str, content_type: str, data: bytes) -> str:
        result = self.graphql(
            FILE_UPLOAD_MUTATION,
            {"contentType": content_type, "filename": filename, "size": len(data)},
        )
        payload = _object(result, "fileUpload")
        _require_success(payload, "fileUpload")
        target = _optional_object(payload, "uploadFile")
        if target is None:
            raise _malformed("uploadFile")
        headers = {_string(entry, "key"): _string(entry, "value") for entry in _objects(target, "headers")}
        headers["Content-Type"] = _string(target, "contentType")
        headers["Cache-Control"] = CACHE_CONTROL
        reply = _put(_string(target, "uploadUrl"), headers, data)
        if not 200 <= reply.status < 300:
            raise _http_error("upload", reply)
        return _string(target, "assetUrl")

    def download(self, url: str, dest: Path, max_bytes: int) -> int:
        if not self._download_allowed(url):
            raise LinearError(f"refusing to download from {url}", status=None, retryable=False, body="")
        with self._lock:
            token = self._access_token(refresh=False)
        conn = _connect(url)
        try:
            conn.request("GET", _target(url), headers={"Authorization": f"Bearer {token}"})
            response = conn.getresponse()
            if not 200 <= response.status < 300:
                raise _http_error("download", _Reply(response.status, response.getheader("Retry-After"), response.read()))
            return _stream_to(response, dest, max_bytes)
        except (OSError, HTTPException) as error:
            raise LinearError(f"download failed: {error}", status=None, retryable=True, body="") from error
        finally:
            conn.close()

    def _download_allowed(self, url: str) -> bool:
        parts = urlsplit(url)
        if parts.scheme == "https" and parts.hostname == UPLOADS_HOST:
            return True
        api = urlsplit(self._api_url)
        return parts.scheme == api.scheme and parts.netloc == api.netloc

    def close(self) -> None:
        with self._lock:
            self._drop_connection()

    def _state_id(self, team_id: str, state_name: str) -> str:
        states = self._states.get(team_id)
        if states is None:
            states = self._load_states(team_id)
            self._states[team_id] = states
        state_id = states.get(state_name)
        if state_id is None:
            raise LinearError(
                f"no workflow state named {state_name!r} on team {team_id}",
                status=None,
                retryable=False,
                body="",
            )
        return state_id

    def _load_states(self, team_id: str) -> dict[str, str]:
        data = self.graphql(WORKFLOW_STATES_QUERY, {"filter": {"team": {"id": {"eq": team_id}}}})
        return {
            _string(node, "name"): _string(node, "id")
            for node in _objects(_object(data, "workflowStates"), "nodes")
        }

    def _execute(self, payload: bytes) -> Mapping[str, object]:
        reply = self._post_api(payload)
        decoded = _json_or_none(reply.body)
        if _rate_limited(decoded):
            raise _TransientError(
                "Linear rate limit",
                status=reply.status,
                body=_text(reply.body),
                retry_after=reply.retry_after,
            )
        if not 200 <= reply.status < 300:
            raise _http_error("Linear request", reply)
        return _data(decoded, reply)

    def _post_api(self, payload: bytes) -> _Reply:
        reply = self._send_api(payload)
        if reply.status != 401:
            return reply
        self._access_token(refresh=True)
        return self._send_api(payload)

    def _send_api(self, payload: bytes) -> _Reply:
        token = self._access_token(refresh=False)
        headers = {"Content-Type": "application/json", "Authorization": f"Bearer {token}"}
        try:
            return _round_trip(self._api_connection(), "POST", self._api_path, headers, payload)
        except (OSError, HTTPException) as error:
            self._drop_connection()
            raise _TransientError(
                f"Linear connection failed: {error}",
                status=None,
                body="",
                retry_after=None,
            ) from error

    def _api_connection(self) -> HTTPConnection:
        if self._conn is None:
            self._conn = _connect(self._api_url)
        return self._conn

    def _drop_connection(self) -> None:
        if self._conn is not None:
            self._conn.close()
            self._conn = None

    def _access_token(self, *, refresh: bool) -> str:
        token = self._token if self._token is not None else _read_token(self._token_path)
        if refresh or token is None or token.expires_at - self._clock() < RENEW_BEFORE_SECONDS:
            token = self._mint()
        self._token = token
        return token.access_token

    def _mint(self) -> _Token:
        body = urlencode(
            {
                "grant_type": "client_credentials",
                "client_id": self._client_id,
                "client_secret": self._client_secret,
                "scope": SCOPE,
            }
        ).encode()
        conn = _connect(self._token_url)
        try:
            reply = _round_trip(conn, "POST", _target(self._token_url), FORM_HEADERS, body)
        except (OSError, HTTPException) as error:
            raise _TransientError(
                f"token request failed: {error}",
                status=None,
                body="",
                retry_after=None,
            ) from error
        finally:
            conn.close()
        if not 200 <= reply.status < 300:
            raise _http_error("token request", reply)
        token = _token_from_response(_json_or_none(reply.body), self._clock())
        _write_token(self._token_path, token)
        return token

    def _backoff_delay(self, attempt: int, retry_after: str | None) -> float:
        delay = _retry_after_seconds(retry_after)
        if delay is None:
            delay = min(MAX_BACKOFF_SECONDS, 2**attempt) * self._jitter()
        return delay


def _connect(url: str) -> HTTPConnection:
    parts = urlsplit(url)
    if parts.scheme == "https":
        return HTTPSConnection(parts.netloc, timeout=TIMEOUT_SECONDS)
    if parts.scheme == "http":
        return HTTPConnection(parts.netloc, timeout=TIMEOUT_SECONDS)
    raise ValueError(f"unsupported URL scheme: {url}")


def _target(url: str) -> str:
    parts = urlsplit(url)
    return urlunsplit(("", "", parts.path, parts.query, ""))


def _round_trip(
    conn: HTTPConnection,
    method: str,
    target: str,
    headers: Mapping[str, str],
    body: bytes,
) -> _Reply:
    conn.request(method, target, body=body, headers=headers)
    response = conn.getresponse()
    data = response.read()
    return _Reply(response.status, response.getheader("Retry-After"), data)


def _put(url: str, headers: Mapping[str, str], data: bytes) -> _Reply:
    conn = _connect(url)
    try:
        return _round_trip(conn, "PUT", _target(url), headers, data)
    except (OSError, HTTPException) as error:
        raise LinearError(f"upload failed: {error}", status=None, retryable=True, body="") from error
    finally:
        conn.close()


def _stream_to(response: HTTPResponse, dest: Path, max_bytes: int) -> int:
    total = 0
    descriptor = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            os.fchmod(handle.fileno(), 0o640)
            while chunk := response.read(CHUNK_BYTES):
                total += len(chunk)
                if total > max_bytes:
                    raise LinearError(
                        f"download exceeds {max_bytes} bytes",
                        status=response.status,
                        retryable=False,
                        body="",
                    )
                handle.write(chunk)
    except BaseException:
        dest.unlink(missing_ok=True)
        raise
    return total


def _read_token(path: Path) -> _Token | None:
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return None
    decoded = _json_or_none(raw)
    if not isinstance(decoded, dict):
        return None
    access_token = decoded.get("access_token")
    expires_at = decoded.get("expires_at")
    if not isinstance(access_token, str) or not isinstance(expires_at, float | int):
        return None
    return _Token(access_token, float(expires_at))


def _write_token(path: Path, token: _Token) -> None:
    temp = path.with_name(path.name + ".tmp")
    body = _encode({"access_token": token.access_token, "expires_at": token.expires_at})
    descriptor = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "wb") as handle:
        handle.write(body)
    os.replace(temp, path)


def _token_from_response(decoded: object, now: float) -> _Token:
    if not isinstance(decoded, dict):
        raise _malformed("token response")
    access_token = decoded.get("access_token")
    expires_in = decoded.get("expires_in")
    if not isinstance(access_token, str) or not isinstance(expires_in, int):
        raise _malformed("token response")
    return _Token(access_token, now + expires_in)


def _data(decoded: object, reply: _Reply) -> Mapping[str, object]:
    if not isinstance(decoded, dict):
        raise LinearError(
            "Linear response is not a JSON object",
            status=reply.status,
            retryable=False,
            body=_text(reply.body),
        )
    if decoded.get("errors"):
        raise LinearError(
            "Linear GraphQL error",
            status=reply.status,
            retryable=False,
            body=_text(reply.body),
        )
    data = decoded.get("data")
    if not isinstance(data, dict):
        raise LinearError(
            "Linear response has no data",
            status=reply.status,
            retryable=False,
            body=_text(reply.body),
        )
    return data


def _rate_limited(decoded: object) -> bool:
    if not isinstance(decoded, dict):
        return False
    errors = decoded.get("errors")
    if not isinstance(errors, list):
        return False
    return any(_error_code(error) == "RATELIMITED" for error in errors)


def _error_code(error: object) -> str | None:
    if not isinstance(error, dict):
        return None
    extensions = error.get("extensions")
    if not isinstance(extensions, dict):
        return None
    code = extensions.get("code")
    return code if isinstance(code, str) else None


def _retryable_status(status: int) -> bool:
    return status == 429 or status >= 500


def _http_error(what: str, reply: _Reply) -> LinearError:
    message = f"{what} failed with HTTP {reply.status}"
    body = _text(reply.body)
    if _retryable_status(reply.status):
        return _TransientError(message, status=reply.status, body=body, retry_after=reply.retry_after)
    return LinearError(message, status=reply.status, retryable=False, body=body)


def _retry_after_seconds(value: str | None) -> float | None:
    if value is None:
        return None
    try:
        seconds = float(value)
    except ValueError:
        return None
    return min(seconds, MAX_BACKOFF_SECONDS)


def _session(data: Mapping[str, object], editor_ids: tuple[str, ...], edits_attributed: bool) -> SessionInfo:
    issue = _optional_object(data, "issue")
    comment = _optional_object(data, "sourceComment")
    return SessionInfo(
        id=_string(data, "id"),
        status=_string(data, "status"),
        creator_id=_optional_child_string(data, "creator", "id"),
        app_user_id=_child_string(data, "appUser", "id"),
        issue=_issue(data),
        source_comment_body=_optional_child_string(data, "sourceComment", "body"),
        issue_creator_id=None if issue is None else _optional_child_string(issue, "creator", "id"),
        description_editor_ids=editor_ids,
        source_comment_author_id=None if comment is None else _optional_child_string(comment, "user", "id"),
        description_edits_attributed=edits_attributed,
    )


def _description_editors(history: Sequence[Mapping[str, object]]) -> tuple[tuple[str, ...], bool]:
    editors: list[str] = []
    attributed = True
    for entry in history:
        ids = [_string(editor, "id") for editor in _optional_objects(entry, "descriptionUpdatedBy")]
        if not ids and _optional_bool(entry, "updatedDescription") is True:
            actor_id = _optional_child_string(entry, "actor", "id")
            if actor_id is None:
                attributed = False
            else:
                ids = [actor_id]
        editors.extend(ids)
    return tuple(dict.fromkeys(editors)), attributed


def _issue(session: Mapping[str, object]) -> IssueInfo | None:
    issue = _optional_object(session, "issue")
    if issue is None:
        return None
    return IssueInfo(
        id=_string(issue, "id"),
        identifier=_string(issue, "identifier"),
        title=_string(issue, "title"),
        description=_optional_string(issue, "description"),
        url=_string(issue, "url"),
        team_id=_child_string(issue, "team", "id"),
        project_name=_optional_child_string(issue, "project", "name"),
        labels=tuple(_string(label, "name") for label in _objects(_object(issue, "labels"), "nodes")),
        state_type=_child_string(issue, "state", "type"),
    )


def _activity(node: Mapping[str, object], session_id: str) -> ActivityInfo:
    content = _object(node, "content")
    return ActivityInfo(
        id=_string(node, "id"),
        session_id=session_id,
        prompt_author_id=_optional_child_string(node, "promptAuthor", "id"),
        signal=_optional_string(node, "signal"),
        kind=_kind(_string(content, "__typename")),
        body=_optional_string(content, "body"),
        created_at=_timestamp(node, "createdAt"),
    )


def _kind(typename: str) -> str:
    return typename.removeprefix("AgentActivity").removesuffix("Content").lower()


def _require_success(payload: Mapping[str, object], name: str) -> None:
    if payload.get("success") is not True:
        raise LinearError(f"{name} reported success=false", status=None, retryable=False, body="")


def _object(parent: Mapping[str, object], key: str) -> Mapping[str, object]:
    value = parent.get(key)
    if not isinstance(value, dict):
        raise _malformed(key)
    return value


def _optional_object(parent: Mapping[str, object], key: str) -> Mapping[str, object] | None:
    value = parent.get(key)
    if value is None:
        return None
    if not isinstance(value, dict):
        raise _malformed(key)
    return value


def _child_string(parent: Mapping[str, object], key: str, field_name: str) -> str:
    return _string(_object(parent, key), field_name)


def _optional_child_string(parent: Mapping[str, object], key: str, field_name: str) -> str | None:
    child = _optional_object(parent, key)
    return None if child is None else _string(child, field_name)


def _string(parent: Mapping[str, object], key: str) -> str:
    value = parent.get(key)
    if not isinstance(value, str):
        raise _malformed(key)
    return value


def _optional_string(parent: Mapping[str, object], key: str) -> str | None:
    value = parent.get(key)
    if value is None:
        return None
    if not isinstance(value, str):
        raise _malformed(key)
    return value


def _bool(parent: Mapping[str, object], key: str) -> bool:
    value = parent.get(key)
    if not isinstance(value, bool):
        raise _malformed(key)
    return value


def _optional_bool(parent: Mapping[str, object], key: str) -> bool | None:
    value = parent.get(key)
    if value is None:
        return None
    if not isinstance(value, bool):
        raise _malformed(key)
    return value


def _timestamp(parent: Mapping[str, object], key: str) -> str:
    value = _string(parent, key)
    try:
        datetime.fromisoformat(value)
    except ValueError as error:
        raise _malformed(key) from error
    return value


def _objects(parent: Mapping[str, object], key: str) -> list[Mapping[str, object]]:
    value = parent.get(key)
    if not isinstance(value, list):
        raise _malformed(key)
    objects: list[Mapping[str, object]] = []
    for item in value:
        if not isinstance(item, dict):
            raise _malformed(key)
        objects.append(item)
    return objects


def _optional_objects(parent: Mapping[str, object], key: str) -> list[Mapping[str, object]]:
    if parent.get(key) is None:
        return []
    return _objects(parent, key)


def _malformed(what: str) -> LinearError:
    return LinearError(f"unexpected Linear response shape at {what}", status=None, retryable=False, body="")


def _json_or_none(raw: bytes) -> object:
    try:
        decoded: object = json.loads(raw)
    except ValueError:
        return None
    return decoded


def _encode(value: Mapping[str, object]) -> bytes:
    return json.dumps(value, separators=(",", ":")).encode()


def _text(raw: bytes) -> str:
    return raw.decode(errors="replace")
