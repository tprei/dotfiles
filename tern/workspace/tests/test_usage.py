import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "agent" / "usage.py"

spec = importlib.util.spec_from_file_location("usage", SCRIPT)
usage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(usage)


def line(entry):
    return json.dumps(entry, separators=(",", ":")) + "\n"


def spent(input_, output, cache_read, cache_write, total, cost):
    return {
        "input": input_,
        "output": output,
        "cacheRead": cache_read,
        "cacheWrite": cache_write,
        "totalTokens": total,
        "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "total": cost},
    }


def message(stamp, body):
    return line({"type": "message", "id": "x", "parentId": None, "timestamp": stamp, "message": body})


def user(stamp):
    return message(stamp, {"role": "user", "content": [{"type": "text", "text": "go"}]})


def reply(stamp, model, used):
    return message(
        stamp,
        {
            "role": "assistant",
            "content": [{"type": "text", "text": 'the "usage":{ of a reply'}],
            "provider": "p",
            "model": model,
            "usage": used,
            "stopReason": "stop",
        },
    )


class BadSessionTest(unittest.TestCase):
    def test_one_odd_session_does_not_take_the_others_down(self):
        stamp = "2026-12-23T10:00:00.000Z"
        sessions = {
            "todo": message(stamp, {"role": "toolResult", "toolName": "todo", "content": {"phases": []}}),
            "stamp": user("2026-12-23T10:00:00Z"),
            "good": user(stamp),
        }
        reports = {}
        with tempfile.TemporaryDirectory() as tmp:
            for name, text in sessions.items():
                path = Path(tmp, name + ".jsonl")
                path.write_text(text)
                reports[name] = usage.report(str(path), None)
        self.assertIn("unknown form", reports["todo"]["error"])
        self.assertIn("unknown form", reports["stamp"]["error"])
        self.assertNotIn("error", reports["good"])


def side(stamp, model, used):
    return line({"type": "model_usage", "id": "x", "parentId": None, "timestamp": stamp, "model": model, "usage": used})


def todo(stamp, tasks):
    return message(
        stamp,
        {
            "role": "toolResult",
            "toolCallId": "call",
            "toolName": "todo",
            "content": [],
            "details": {"phases": [{"name": "Build", "tasks": tasks}]},
        },
    )


MAIN = "".join(
    [
        line({"type": "title", "v": 1, "title": "Chat", "updatedAt": "2026-12-23T10:00:00.000Z"}),
        line({"type": "session", "version": 3, "id": "s", "timestamp": "2026-12-23T10:00:00.000Z", "cwd": "/w"}),
        line({"type": "thinking_level_change", "id": "x", "timestamp": "2026-12-23T10:00:00.000Z", "thinkingLevel": "high"}),
        side("2026-12-23T10:00:00.500Z", "a", spent(100, 10, 0, 0, 110, 0.001)),
        user("2026-12-23T10:00:01.000Z"),
        reply("2026-12-23T10:00:02.000Z", "a", spent(1000, 200, 0, 300, 1500, 0.10)),
        todo("2026-12-23T10:00:02.100Z", [{"content": "First", "status": "in_progress"}]),
        reply("2026-12-23T10:00:03.000Z", "a", spent(50, 100, 1500, 0, 1650, 0.05)),
        user("2026-12-23T10:01:00.000Z"),
        reply("2026-12-23T10:01:01.000Z", "b", spent(10, 20, 1650, 0, 1680, 0.20)),
        line({"type": "compaction", "id": "x", "timestamp": "2026-12-23T10:01:02.000Z", "tokensBefore": 1680, "tokensAfter": 400}),
        todo(
            "2026-12-23T10:01:03.000Z",
            [{"content": "First", "status": "completed"}, {"content": "Second", "status": "blocked"}],
        ),
    ]
)
PARTIAL = reply("2026-12-23T10:02:00.000Z", "a", spent(9, 9, 9, 9, 36, 5.0))[:-1]


class UsageTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.session = root / "chat.jsonl"
        self.session.write_text(MAIN + PARTIAL)
        (root / "chat" / "Alpha").mkdir(parents=True)
        (root / "chat" / "Alpha.jsonl").write_text(
            reply("2026-12-23T10:00:02.500Z", "b", spent(1000, 1000, 0, 0, 2000, 0.30))
        )
        (root / "chat" / "Alpha" / "Beta.jsonl").write_text(
            side("2026-12-23T10:01:01.500Z", "a", spent(5, 5, 0, 0, 10, 0.01))
        )
        self.missing = root / "gone.jsonl"

    def run_script(self, *args, stdin=None):
        command = [sys.executable, "-" if stdin else str(SCRIPT), *args]
        done = subprocess.run(command, input=stdin, capture_output=True, text=True, check=True)
        return json.loads(done.stdout)

    def test_totals_include_subagents_and_skip_the_partial_line(self):
        [found] = self.run_script(str(self.session))["sessions"]
        self.assertAlmostEqual(found["cost"]["main"], 0.351)
        self.assertAlmostEqual(found["cost"]["subagents"], 0.31)
        self.assertAlmostEqual(found["cost"]["total"], 0.661)
        self.assertEqual(found["tokens"], {"input": 2165, "output": 1335, "cache_read": 3150, "cache_write": 300})
        self.assertEqual(found["requests"], 6)
        self.assertEqual(found["effort"], "high")
        self.assertEqual(found["started_ms"], 1798020000000)
        self.assertEqual(found["updated_ms"], 1798020063000)

    def test_context_follows_a_later_compaction_and_turns_carry_their_cost(self):
        [found] = self.run_script(str(self.session))["sessions"]
        self.assertEqual(found["context_tokens"], 400)
        self.assertEqual(found["compactions"], 1)
        first, second = found["turns"]
        self.assertAlmostEqual(first["cost"], 0.45)
        self.assertEqual(first["context"], 1650)
        self.assertAlmostEqual(second["cost"], 0.21)
        self.assertEqual(second["context"], 400)

    def test_subagents_and_models_are_summed(self):
        [found] = self.run_script(str(self.session))["sessions"]
        self.assertEqual(
            [(sub["name"], sub["model"], sub["tokens"]) for sub in found["subs"]],
            [("Alpha", "b", 2000), ("Alpha.Beta", None, 10)],
        )
        self.assertEqual([(model["name"], model["tokens"]) for model in found["models"]], [("b", 3680), ("a", 3270)])
        self.assertAlmostEqual(found["models"][0]["cost"], 0.50)
        self.assertAlmostEqual(found["models"][1]["cost"], 0.161)

    def test_todos_come_from_the_last_result(self):
        [found] = self.run_script(str(self.session))["sessions"]
        self.assertEqual(
            found["todos"],
            [{"name": "Build", "tasks": [{"text": "First", "status": "completed"}, {"text": "Second", "status": "pending"}]}],
        )

    def test_a_missing_file_fails_alone_when_piped_to_the_interpreter(self):
        answer = self.run_script(str(self.missing), str(self.session), stdin=SCRIPT.read_text())
        self.assertEqual(answer["v"], 1)
        gone, found = answer["sessions"]
        self.assertEqual(gone, {"key": str(self.missing), "error": "The session file is not there"})
        self.assertEqual(found["requests"], 6)

    def test_a_pane_without_a_chat_says_so(self):
        with tempfile.TemporaryDirectory() as empty:
            usage.PROC = empty
            self.assertEqual(
                usage.report("pane:7", 7), {"key": "pane:7", "error": "Pane 7 runs 0 omp chats, expected one"}
            )


if __name__ == "__main__":
    unittest.main()
