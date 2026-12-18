import hashlib
import hmac
import importlib
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"))

webhook = importlib.import_module("linear_agents.webhook")

SECRET = "test-secret"
NOW_MS = 1_800_000_000_000


def _signed(payload: object, secret: str = SECRET) -> tuple[str, bytes]:
    body = json.dumps(payload).encode()
    return hmac.new(secret.encode(), body, hashlib.sha256).hexdigest(), body


def _session_payload(action: str, *, timestamp: int = NOW_MS, activity: dict[str, object] | None = None) -> dict[str, object]:
    payload: dict[str, object] = {
        "type": "AgentSessionEvent",
        "action": action,
        "webhookId": "wh-1",
        "webhookTimestamp": timestamp,
        "appUserId": "app-user",
        "agentSession": {"id": "sess-1"},
    }
    if activity is not None:
        payload["agentActivity"] = activity
    return payload


class ParseSessionEventTest(unittest.TestCase):
    def test_created_event_decodes_fields(self) -> None:
        signature, body = _signed(_session_payload("created"))

        event = webhook.parse_session_event(SECRET, signature, body, NOW_MS)

        self.assertEqual(
            event,
            webhook.SessionEvent(
                webhook_id="wh-1",
                action="created",
                session_id="sess-1",
                activity_id=None,
                signal=None,
                app_user_id="app-user",
            ),
        )
        self.assertEqual(event.job_kind, "created")

    def test_prompted_stop_signal_maps_to_stop_job(self) -> None:
        activity = {"id": "act-9", "signal": "stop"}
        signature, body = _signed(_session_payload("prompted", activity=activity))

        event = webhook.parse_session_event(SECRET, signature, body, NOW_MS)

        self.assertEqual(event.activity_id, "act-9")
        self.assertEqual(event.job_kind, "stop")

    def test_prompted_without_signal_maps_to_prompted_job(self) -> None:
        activity = {"id": "act-9", "signal": None}
        signature, body = _signed(_session_payload("prompted", activity=activity))

        event = webhook.parse_session_event(SECRET, signature, body, NOW_MS)

        self.assertEqual(event.job_kind, "prompted")

    def test_wrong_secret_is_rejected(self) -> None:
        signature, body = _signed(_session_payload("created"), secret="other")

        with self.assertRaises(webhook.WebhookError):
            webhook.parse_session_event(SECRET, signature, body, NOW_MS)

    def test_missing_signature_is_rejected(self) -> None:
        _, body = _signed(_session_payload("created"))

        with self.assertRaises(webhook.WebhookError):
            webhook.parse_session_event(SECRET, None, body, NOW_MS)

    def test_malformed_body_with_valid_signature_is_rejected(self) -> None:
        body = b"{not json"
        signature = hmac.new(SECRET.encode(), body, hashlib.sha256).hexdigest()

        with self.assertRaises(webhook.WebhookError):
            webhook.parse_session_event(SECRET, signature, body, NOW_MS)

    def test_stale_timestamp_is_rejected(self) -> None:
        signature, body = _signed(_session_payload("created", timestamp=NOW_MS - 60_001))

        with self.assertRaises(webhook.WebhookError):
            webhook.parse_session_event(SECRET, signature, body, NOW_MS)

    def test_timestamp_at_the_window_edge_is_accepted(self) -> None:
        signature, body = _signed(_session_payload("created", timestamp=NOW_MS - 60_000))

        self.assertIsNotNone(webhook.parse_session_event(SECRET, signature, body, NOW_MS))

    def test_other_webhook_type_is_ignored(self) -> None:
        payload = _session_payload("created")
        payload["type"] = "IssueEvent"
        signature, body = _signed(payload)

        self.assertIsNone(webhook.parse_session_event(SECRET, signature, body, NOW_MS))

    def test_prompted_without_activity_is_rejected(self) -> None:
        signature, body = _signed(_session_payload("prompted"))

        with self.assertRaises(webhook.WebhookError):
            webhook.parse_session_event(SECRET, signature, body, NOW_MS)


if __name__ == "__main__":
    unittest.main()
