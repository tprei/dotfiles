import sys
import unittest
from collections.abc import Mapping
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"))

from linear_agents.bridge import Bridge, OutputImage, TicketRef, TurnOutcome
from linear_agents.omp_log import ToolCall, TurnEnd, decode_line

SESSION = "session-1"
TICKET = TicketRef(identifier="ENG-12", issue_id="issue-1", team_id="team-1", session_id=SESSION)
PR_12 = "https://github.com/acme/app/pull/12"
PR_13 = "https://github.com/acme/app/pull/13"


def no_images() -> list[OutputImage]:
    return []


class FakeLinearError(Exception):
    def __init__(self, status: int, retryable: bool, body: str) -> None:
        super().__init__(body)
        self.status = status
        self.retryable = retryable
        self.body = body


class FakeClock:
    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now


class FakeLinear:
    def __init__(self) -> None:
        self.failures: dict[str, list[Exception]] = {}
        self.activities: list[tuple[str, dict[str, str]]] = []
        self.urls: list[tuple[str, list[tuple[str, str]]]] = []
        self.states: list[tuple[str, str, str]] = []
        self.unarchived: list[str] = []
        self.uploads: list[tuple[str, str, bytes]] = []

    def _fail_next(self, method: str) -> None:
        queued = self.failures.get(method)
        if queued:
            raise queued.pop(0)

    def create_activity(self, session_id: str, content: Mapping[str, str]) -> None:
        self._fail_next("create_activity")
        self.activities.append((session_id, dict(content)))

    def add_session_urls(self, session_id: str, urls: list[tuple[str, str]]) -> None:
        self._fail_next("add_session_urls")
        self.urls.append((session_id, list(urls)))

    def set_issue_state(self, issue_id: str, team_id: str, state_name: str) -> None:
        self._fail_next("set_issue_state")
        self.states.append((issue_id, team_id, state_name))

    def unarchive_issue(self, issue_id: str) -> None:
        self.unarchived.append(issue_id)

    def upload(self, filename: str, content_type: str, data: bytes) -> str:
        self.uploads.append((filename, content_type, data))
        return f"https://uploads.example/{filename}"


class DecodeLineTest(unittest.TestCase):
    def test_bash_call_reports_first_line_of_command(self) -> None:
        line = (
            r'{"type":"message","timestamp":"2026-12-18T10:00:00.000Z","message":{"role":"assistant",'
            r'"stopReason":"toolUse","content":[{"type":"thinking","thinking":"run tests"},'
            r'{"type":"toolCall","name":"bash","arguments":{"command":"pytest -q\nls"}}]}}'
        )
        self.assertEqual(decode_line(line), [ToolCall(name="bash", summary="pytest -q")])

    def test_long_bash_summary_is_capped_at_120_characters(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":'
            r'[{"type":"toolCall","name":"bash","arguments":{"command":"' + "x" * 130 + r'"}}]}}'
        )
        self.assertEqual(decode_line(line), [ToolCall(name="bash", summary="x" * 120)])

    def test_edit_reads_path_from_hashline_input_and_write_from_path(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":['
            r'{"type":"toolCall","name":"edit","arguments":{"i":"Fix","input":"[src/app.py#AE43]\nPUT 3.=4:\n+x"}},'
            r'{"type":"toolCall","name":"write","arguments":{"i":"Note","path":"notes/a.md","content":"x"}}]}}'
        )
        self.assertEqual(
            decode_line(line),
            [ToolCall(name="edit", summary="src/app.py"), ToolCall(name="write", summary="notes/a.md")],
        )

    def test_task_reads_agent_names_from_input_key_and_skips_missing_agents(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":['
            r'{"type":"toolCall","name":"task","input":{"tasks":[{"agent":"explore","task":"a"},'
            r'{"name":"x","task":"b"},{"agent":"reviewer","task":"c"}]}}]}}'
        )
        self.assertEqual(decode_line(line), [ToolCall(name="task", summary="explore, reviewer")])

    def test_other_tools_have_empty_summary(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":['
            r'{"type":"toolCall","name":"read","arguments":{"path":"a.md"}}]}}'
        )
        self.assertEqual(decode_line(line), [ToolCall(name="read", summary="")])

    def test_stop_turn_joins_text_parts(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"stop","content":['
            r'{"type":"text","text":"Done."},{"type":"thinking","thinking":"x"},'
            r'{"type":"text","text":"[linear:done]"}]}}'
        )
        self.assertEqual(decode_line(line), [TurnEnd(text="Done.\n[linear:done]", stop_reason="stop", error=None)])

    def test_error_turn_carries_error_message(self) -> None:
        line = (
            r'{"type":"message","message":{"role":"assistant","stopReason":"error",'
            r'"errorMessage":"rate limited","content":[]}}'
        )
        self.assertEqual(decode_line(line), [TurnEnd(text="", stop_reason="error", error="rate limited")])

    def test_unrelated_records_are_ignored(self) -> None:
        lines = [
            r'{"type":"message","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}',
            r'{"type":"message","message":{"role":"toolResult","content":[]}}',
            r'{"type":"custom","data":{}}',
            r'{"type":"model_usage","usage":{}}',
        ]
        for line in lines:
            with self.subTest(line=line):
                self.assertEqual(decode_line(line), [])

    def test_malformed_lines_decode_to_nothing(self) -> None:
        for line in ["", "{", "[1,2]", "null"]:
            with self.subTest(line=line):
                self.assertEqual(decode_line(line), [])


class BridgeTest(unittest.TestCase):
    def setUp(self) -> None:
        self.linear = FakeLinear()
        self.clock = FakeClock()
        self.bridge = Bridge(self.linear, clock=self.clock)

    def test_tool_calls_coalesce_until_window_elapses(self) -> None:
        outcome = self.bridge.feed(
            TICKET,
            [ToolCall(name="bash", summary="git status"), ToolCall(name="bash", summary="pytest -q")],
            no_images,
            frozenset(),
        )
        self.assertIsNone(outcome)
        self.clock.now = 29.0
        self.bridge.flush_due()
        self.assertEqual(self.linear.activities, [])
        self.clock.now = 30.0
        self.bridge.flush_due()
        self.assertEqual(
            self.linear.activities,
            [
                (
                    SESSION,
                    {
                        "type": "action",
                        "action": "Worked",
                        "parameter": "Ran 2",
                        "result": "- Ran git status\n- Ran pytest -q",
                    },
                )
            ],
        )

    def test_turn_end_flushes_buffered_actions_before_the_turn(self) -> None:
        outcome = self.bridge.feed(
            TICKET,
            [ToolCall(name="edit", summary="src/app.py"), TurnEnd("Changed it.\n[linear:done]", "stop", None)],
            no_images,
            frozenset(),
        )
        self.assertEqual(outcome, TurnOutcome(sentinel="done", pr_urls=()))
        self.assertEqual(
            self.linear.activities,
            [
                (SESSION, {"type": "action", "action": "Edited", "parameter": "src/app.py"}),
                (SESSION, {"type": "response", "body": "Changed it."}),
            ],
        )
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "Needs input")])

    def test_each_sentinel_maps_to_its_activity_and_state(self) -> None:
        cases = [
            ("Which one?\n[linear:question]", "elicitation", "Which one?", "question"),
            ("Blocked on creds.\n[linear:blocked]", "error", "Blocked on creds.", "blocked"),
            ("Done.\n[linear:done]", "response", "Done.", "done"),
        ]
        for text, activity_type, body, sentinel in cases:
            with self.subTest(sentinel=sentinel):
                linear = FakeLinear()
                bridge = Bridge(linear, clock=FakeClock())
                outcome = bridge.feed(TICKET, [TurnEnd(text, "stop", None)], no_images, frozenset())
                self.assertEqual(outcome, TurnOutcome(sentinel=sentinel, pr_urls=()))
                self.assertEqual(linear.activities, [(SESSION, {"type": activity_type, "body": body})])
                self.assertEqual(linear.states, [("issue-1", "team-1", "Needs input")])

    def test_missing_sentinel_is_progress_without_state_change(self) -> None:
        outcome = self.bridge.feed(
            TICKET, [TurnEnd("Waiting for the build job", "stop", None)], no_images, frozenset()
        )
        self.assertEqual(outcome, TurnOutcome(sentinel="progress", pr_urls=()))
        self.assertEqual(
            self.linear.activities, [(SESSION, {"type": "thought", "body": "Waiting for the build job"})]
        )
        self.assertEqual(self.linear.states, [])

    def test_mermaid_fence_is_kept_verbatim(self) -> None:
        text = "Flow:\n```mermaid\ngraph TD\nA-->B\n```\n[linear:question]"
        self.bridge.feed(TICKET, [TurnEnd(text, "stop", None)], no_images, frozenset())
        self.assertEqual(
            self.linear.activities,
            [(SESSION, {"type": "elicitation", "body": "Flow:\n```mermaid\ngraph TD\nA-->B\n```"})],
        )

    def test_images_are_uploaded_and_linked(self) -> None:
        images = [OutputImage(name="plot.png", data=b"png-bytes")]
        self.bridge.feed(
            TICKET,
            [TurnEnd("Chart attached.\n[linear:done]", "stop", None)],
            lambda: images,
            frozenset(),
        )
        self.assertEqual(self.linear.uploads, [("plot.png", "image/png", b"png-bytes")])
        self.assertEqual(
            self.linear.activities,
            [
                (
                    SESSION,
                    {
                        "type": "response",
                        "body": "Chart attached.\n\n![plot.png](https://uploads.example/plot.png)",
                    },
                )
            ],
        )

    def test_pr_links_are_added_once_and_known_prs_are_skipped(self) -> None:
        text = f"Opened {PR_12} and {PR_13}.\n[linear:done]"
        outcome = self.bridge.feed(TICKET, [TurnEnd(text, "stop", None)], no_images, frozenset({PR_12}))
        self.assertEqual(outcome, TurnOutcome(sentinel="done", pr_urls=(PR_12, PR_13)))
        self.assertEqual(self.linear.urls, [(SESSION, [("PR acme/app#13", PR_13)])])
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "In Review")])
        self.assertEqual(
            self.linear.activities,
            [(SESSION, {"type": "response", "body": f"Opened {PR_12} and {PR_13}."})],
        )

    def test_archived_issue_is_unarchived_and_retried_once(self) -> None:
        self.linear.failures = {"create_activity": [FakeLinearError(409, False, "Issue is archived")]}
        self.bridge.feed(TICKET, [TurnEnd("Hi\n[linear:question]", "stop", None)], no_images, frozenset())
        self.assertEqual(self.linear.unarchived, ["issue-1"])
        self.assertEqual(self.linear.activities, [(SESSION, {"type": "elicitation", "body": "Hi"})])

    def test_retryable_action_failure_keeps_batch_for_the_next_flush(self) -> None:
        self.bridge.feed(TICKET, [ToolCall(name="bash", summary="make")], no_images, frozenset())
        self.linear.failures = {"create_activity": [FakeLinearError(429, True, "rate limited")]}
        self.clock.now = 30.0
        with self.assertLogs("linear_agents.bridge", "WARNING"):
            self.bridge.flush_due()
        self.assertEqual(self.linear.activities, [])
        self.bridge.flush_due()
        self.assertEqual(
            self.linear.activities,
            [(SESSION, {"type": "action", "action": "Ran", "parameter": "make"})],
        )

    def test_retryable_action_failure_during_feed_does_not_raise(self) -> None:
        self.bridge.feed(TICKET, [ToolCall(name="bash", summary="make")], no_images, frozenset())
        self.linear.failures = {"create_activity": [FakeLinearError(429, True, "rate limited")]}
        self.clock.now = 30.0
        with self.assertLogs("linear_agents.bridge", "WARNING"):
            outcome = self.bridge.feed(
                TICKET, [ToolCall(name="bash", summary="pytest")], no_images, frozenset()
            )
        self.assertIsNone(outcome)
        self.bridge.flush_due()
        self.assertEqual(
            self.linear.activities,
            [
                (
                    SESSION,
                    {
                        "type": "action",
                        "action": "Worked",
                        "parameter": "Ran 2",
                        "result": "- Ran make\n- Ran pytest",
                    },
                )
            ],
        )

    def test_non_retryable_action_failure_is_dropped_so_the_turn_still_posts(self) -> None:
        self.bridge.feed(TICKET, [ToolCall(name="bash", summary="make")], no_images, frozenset())
        self.linear.failures = {"create_activity": [FakeLinearError(400, False, "invalid parameter")]}
        self.clock.now = 30.0
        with self.assertLogs("linear_agents.bridge", "WARNING"):
            self.bridge.flush_due()
        outcome = self.bridge.feed(
            TICKET, [TurnEnd("Done.\n[linear:done]", "stop", None)], no_images, frozenset()
        )
        self.assertEqual(outcome, TurnOutcome(sentinel="done", pr_urls=()))
        self.assertEqual(self.linear.activities, [(SESSION, {"type": "response", "body": "Done."})])

    def test_replayed_line_does_not_repost_completed_actions_or_response(self) -> None:
        line = [ToolCall(name="edit", summary="src/app.py"), TurnEnd("Done.\n[linear:done]", "stop", None)]
        self.linear.failures = {"set_issue_state": [FakeLinearError(503, True, "unavailable")]}
        with self.assertRaises(FakeLinearError):
            self.bridge.feed(TICKET, line, no_images, frozenset())
        self.bridge.feed(TICKET, line, no_images, frozenset())
        self.assertEqual(
            self.linear.activities,
            [
                (SESSION, {"type": "action", "action": "Edited", "parameter": "src/app.py"}),
                (SESSION, {"type": "response", "body": "Done."}),
            ],
        )
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "Needs input")])

    def test_replayed_turn_end_does_not_reupload_images(self) -> None:
        images = [OutputImage(name="plot.png", data=b"png-bytes")]
        line = [TurnEnd("Chart.\n[linear:done]", "stop", None)]
        self.linear.failures = {"create_activity": [FakeLinearError(503, True, "unavailable")]}
        with self.assertRaises(FakeLinearError):
            self.bridge.feed(TICKET, line, lambda: images, frozenset())
        self.bridge.feed(TICKET, line, lambda: images, frozenset())
        self.assertEqual(self.linear.uploads, [("plot.png", "image/png", b"png-bytes")])
        self.assertEqual(
            self.linear.activities,
            [
                (
                    SESSION,
                    {
                        "type": "response",
                        "body": "Chart.\n\n![plot.png](https://uploads.example/plot.png)",
                    },
                )
            ],
        )

    def test_replayed_turn_end_does_not_readd_session_urls(self) -> None:
        line = [TurnEnd(f"Opened {PR_12}.\n[linear:done]", "stop", None)]
        self.linear.failures = {"create_activity": [FakeLinearError(503, True, "unavailable")]}
        with self.assertRaises(FakeLinearError):
            self.bridge.feed(TICKET, line, no_images, frozenset())
        self.bridge.feed(TICKET, line, no_images, frozenset())
        self.assertEqual(self.linear.urls, [(SESSION, [("PR acme/app#12", PR_12)])])
        self.assertEqual(
            self.linear.activities,
            [(SESSION, {"type": "response", "body": f"Opened {PR_12}."})],
        )
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "In Review")])

    def test_non_retryable_turn_failure_lets_the_same_text_post_again(self) -> None:
        images = [OutputImage(name="plot.png", data=b"png-bytes")]
        line = [TurnEnd("Chart.\n[linear:done]", "stop", None)]
        self.linear.failures = {"create_activity": [FakeLinearError(400, False, "invalid body")]}
        with self.assertRaises(FakeLinearError):
            self.bridge.feed(TICKET, line, lambda: images, frozenset())
        self.bridge.feed(TICKET, line, lambda: images, frozenset())
        self.assertEqual(self.linear.uploads, [("plot.png", "image/png", b"png-bytes")] * 2)
        self.assertEqual(
            self.linear.activities,
            [
                (
                    SESSION,
                    {
                        "type": "response",
                        "body": "Chart.\n\n![plot.png](https://uploads.example/plot.png)",
                    },
                )
            ],
        )

    def test_identical_turn_end_after_completion_posts_again(self) -> None:
        line = [TurnEnd("Done.\n[linear:done]", "stop", None)]
        self.bridge.feed(TICKET, line, no_images, frozenset())
        self.bridge.feed(TICKET, line, no_images, frozenset())
        self.assertEqual(self.linear.activities, [(SESSION, {"type": "response", "body": "Done."})] * 2)

    def test_error_turn_posts_error_and_needs_input(self) -> None:
        outcome = self.bridge.feed(TICKET, [TurnEnd("", "error", "rate limited")], no_images, frozenset())
        self.assertEqual(outcome, TurnOutcome(sentinel="error", pr_urls=()))
        self.assertEqual(
            self.linear.activities,
            [(SESSION, {"type": "error", "body": "omp stopped with an error: rate limited"})],
        )
        self.assertEqual(self.linear.states, [("issue-1", "team-1", "Needs input")])


if __name__ == "__main__":
    unittest.main()
