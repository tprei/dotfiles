from __future__ import annotations

import http.client
import json
import urllib.parse
from dataclasses import dataclass

SOCKET_TIMEOUT_S = 60.0
POLL_GRACE_S = 10.0
MAX_BODY_BYTES = 64 * 1024


class HubError(Exception):
    """The hub could not be reached or answered unexpectedly."""


class JobGone(HubError):
    """The hub no longer has the job."""


@dataclass(frozen=True)
class HubJob:
    id: int
    kind: str
    agent_session_id: str
    activity_id: str | None


class HubClient:
    def __init__(self, base_url: str, box: str, token: str) -> None:
        parts = urllib.parse.urlsplit(base_url)
        self._secure = parts.scheme == "https"
        self._host = parts.hostname or ""
        self._port = parts.port
        self._prefix = parts.path.rstrip("/")
        self._box = box
        self._headers = {"Authorization": f"Bearer {token}"}
        self._conn: http.client.HTTPConnection | None = None

    def poll(self, wait_s: int, created: bool) -> HubJob | None:
        query = urllib.parse.urlencode({"box": self._box, "wait": wait_s, "created": int(created)})
        status, body = self._request("GET", f"/jobs?{query}", wait_s + POLL_GRACE_S)
        if status == 204:
            return None
        if status != 200:
            raise HubError(f"poll returned {status}")
        return _decode_job(body)

    def ack(self, job_id: int) -> None:
        status, _ = self._request("POST", f"/jobs/{job_id}/ack", SOCKET_TIMEOUT_S)
        if status == 404:
            raise JobGone(f"ack {job_id} returned 404")
        if not 200 <= status < 300:
            raise HubError(f"ack {job_id} returned {status}")

    def heartbeat(self) -> None:
        status, _ = self._request("POST", f"/heartbeat?{urllib.parse.urlencode({'box': self._box})}", SOCKET_TIMEOUT_S)
        if not 200 <= status < 300:
            raise HubError(f"heartbeat returned {status}")

    def close(self) -> None:
        if self._conn is not None:
            self._conn.close()
            self._conn = None

    def _request(self, method: str, path: str, timeout_s: float) -> tuple[int, bytes]:
        reused = self._conn is not None
        try:
            return self._exchange(method, path, timeout_s)
        except TimeoutError as error:
            self.close()
            raise HubError(f"{method} {path}: {error}") from error
        except (OSError, http.client.HTTPException) as error:
            self.close()
            if not reused:
                raise HubError(f"{method} {path}: {error}") from error
        try:
            return self._exchange(method, path, timeout_s)
        except (OSError, http.client.HTTPException) as error:
            self.close()
            raise HubError(f"{method} {path}: {error}") from error

    def _exchange(self, method: str, path: str, timeout_s: float) -> tuple[int, bytes]:
        if self._conn is None:
            self._conn = self._connect()
        self._conn.timeout = timeout_s
        if self._conn.sock is not None:
            self._conn.sock.settimeout(timeout_s)
        self._conn.request(method, self._prefix + path, headers=self._headers)
        response = self._conn.getresponse()
        body = response.read(MAX_BODY_BYTES + 1)
        if len(body) > MAX_BODY_BYTES:
            self.close()
            raise HubError(f"{method} {path}: response exceeds {MAX_BODY_BYTES} bytes")
        if response.will_close:
            self.close()
        return response.status, body

    def _connect(self) -> http.client.HTTPConnection:
        if self._secure:
            return http.client.HTTPSConnection(self._host, self._port, timeout=SOCKET_TIMEOUT_S)
        return http.client.HTTPConnection(self._host, self._port, timeout=SOCKET_TIMEOUT_S)


def _decode_job(body: bytes) -> HubJob:
    try:
        data = json.loads(body)
    except ValueError as error:
        raise HubError(f"job is not JSON: {error}") from error
    if not isinstance(data, dict):
        raise HubError("job is not an object")
    job_id = data.get("id")
    kind = data.get("kind")
    session_id = data.get("agent_session_id")
    activity_id = data.get("activity_id")
    if (
        not isinstance(job_id, int)
        or isinstance(job_id, bool)
        or not isinstance(kind, str)
        or not isinstance(session_id, str)
        or not (activity_id is None or isinstance(activity_id, str))
    ):
        raise HubError("job has an unexpected shape")
    return HubJob(job_id, kind, session_id, activity_id)
