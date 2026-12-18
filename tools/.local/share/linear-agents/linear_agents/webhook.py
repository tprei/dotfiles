import hashlib
import hmac
import json
from collections.abc import Mapping
from dataclasses import dataclass

MAX_SKEW_MS = 60_000
SESSION_EVENT_TYPE = "AgentSessionEvent"


class WebhookError(Exception):
    pass


@dataclass(frozen=True)
class SessionEvent:
    webhook_id: str
    action: str
    session_id: str
    activity_id: str | None
    signal: str | None
    app_user_id: str

    @property
    def job_kind(self) -> str:
        if self.action == "created":
            return "created"
        if self.signal == "stop":
            return "stop"
        return "prompted"


def parse_session_event(
    secret: str, signature: str | None, body: bytes, now_ms: int
) -> SessionEvent | None:
    if signature is None or not _signature_matches(secret, signature, body):
        raise WebhookError("signature mismatch")
    try:
        decoded: object = json.loads(body)
    except ValueError as error:
        raise WebhookError("body is not JSON") from error
    if not isinstance(decoded, Mapping):
        raise WebhookError("body is not an object")
    if abs(now_ms - _number(decoded, "webhookTimestamp")) > MAX_SKEW_MS:
        raise WebhookError("webhook timestamp outside the accepted window")
    if decoded.get("type") != SESSION_EVENT_TYPE:
        return None
    action = _text(decoded, "action")
    if action not in ("created", "prompted"):
        return None
    activity = _optional_object(decoded, "agentActivity")
    if activity is None and action == "prompted":
        raise WebhookError("prompted event without agentActivity")
    return SessionEvent(
        webhook_id=_text(decoded, "webhookId"),
        action=action,
        session_id=_text(_object(decoded, "agentSession"), "id"),
        activity_id=None if activity is None else _text(activity, "id"),
        signal=None if activity is None else _optional_text(activity, "signal"),
        app_user_id=_text(decoded, "appUserId"),
    )


def _signature_matches(secret: str, signature: str, body: bytes) -> bool:
    expected = hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected.encode(), signature.encode("utf-8", "replace"))


def _text(data: Mapping[str, object], key: str) -> str:
    value = data.get(key)
    if not isinstance(value, str):
        raise WebhookError(f"{key} must be a string")
    return value


def _optional_text(data: Mapping[str, object], key: str) -> str | None:
    value = data.get(key)
    if value is None:
        return None
    if not isinstance(value, str):
        raise WebhookError(f"{key} must be a string or null")
    return value


def _number(data: Mapping[str, object], key: str) -> float:
    value = data.get(key)
    if isinstance(value, bool) or not isinstance(value, int | float):
        raise WebhookError(f"{key} must be a number")
    return float(value)


def _object(data: Mapping[str, object], key: str) -> Mapping[str, object]:
    value = data.get(key)
    if not isinstance(value, Mapping):
        raise WebhookError(f"{key} must be an object")
    return value


def _optional_object(data: Mapping[str, object], key: str) -> Mapping[str, object] | None:
    value = data.get(key)
    if value is None:
        return None
    if not isinstance(value, Mapping):
        raise WebhookError(f"{key} must be an object or null")
    return value
