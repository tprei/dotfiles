import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


HOOK = Path(__file__).resolve().parents[2] / "claude" / ".claude" / "hooks" / "herdr-app-session.py"
SESSION = "1ebb3e87-6b00-44f3-bb3c-117d1cc68aab"
TRANSCRIPT = "/Users/me/.claude/projects/-Users-me-code app/%s.jsonl" % SESSION


class SessionHookTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.record = self.root / "record"
        self.hc('printf "%s\\n" "$@" > "$HC_TEST_RECORD"\n')

    def hc(self, body: str) -> None:
        path = self.bin / "hc"
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def run_hook(self, event, terminal: str = "t9", path: str | None = None, args=()) -> subprocess.CompletedProcess:
        environment = {"PATH": path or "%s:/usr/bin:/bin" % self.bin, "HC_TEST_RECORD": str(self.record)}
        if terminal:
            environment["HC_TERMINAL_ID"] = terminal
        stdin = event if isinstance(event, str) else json.dumps(event)
        completed = subprocess.run([sys.executable, str(HOOK), *args], input=stdin, env=environment, capture_output=True,
                                   text=True, timeout=10)
        self.assertEqual((completed.returncode, completed.stdout, completed.stderr), (0, "", ""))
        return completed

    def event(self, **extra) -> dict:
        return {"session_id": SESSION, "transcript_path": TRANSCRIPT, "hook_event_name": "SessionStart",
                "source": "startup", **extra}

    def test_labels_the_terminal_with_the_session(self):
        for source in ["startup", "resume", "clear", "compact"]:
            with self.subTest(source=source):
                self.record.unlink(missing_ok=True)
                self.run_hook(self.event(source=source))
                self.assertEqual(self.record.read_text().splitlines(),
                                 ["label", "t9", "claude.session=%s" % SESSION, "claude.transcript=%s" % TRANSCRIPT])

    def rollout(self, meta) -> str:
        path = self.root / "rollout-2026-12-11T14-27-33-01a26580-8cb6-73b2-9706-b8a267fc5215.jsonl"
        path.write_text(json.dumps({"type": "session_meta", "payload": meta}) + "\n")
        return str(path)

    def test_labels_codex_sessions(self):
        rollout = self.rollout({"id": "01a26580", "cwd": "/home/me/app", "thread_source": "user", "source": "cli"})
        self.run_hook(self.event(session_id="01a26580", transcript_path=rollout), args=["--agent", "codex"])
        self.assertEqual(self.record.read_text().splitlines(),
                         ["label", "t9", "codex.session=01a26580", "codex.transcript=%s" % rollout])

    def test_skips_codex_subagent_rollouts(self):
        for meta in [{"thread_source": "subagent"}, {"source": {"subagent": {"thread_spawn": {"depth": 1}}}}]:
            with self.subTest(meta=meta):
                rollout = self.rollout(meta)
                self.run_hook(self.event(transcript_path=rollout), args=["--agent", "codex"])
                self.assertFalse(self.record.exists())

    def test_codex_labels_when_the_rollout_is_not_readable_yet(self):
        self.run_hook(self.event(transcript_path=str(self.root / "missing.jsonl")), args=["--agent", "codex"])
        self.assertEqual(self.record.read_text().splitlines()[2], "codex.session=%s" % SESSION)

    def test_unknown_agent_falls_back_to_claude(self):
        self.run_hook(self.event(), args=["--agent", "gemini"])
        self.assertEqual(self.record.read_text().splitlines()[2], "claude.session=%s" % SESSION)

    def test_skips_subagent_sessions(self):
        self.run_hook(self.event(agent_id="agent-1", agent_type="worker"))
        self.assertFalse(self.record.exists())

    def test_does_nothing_outside_the_app(self):
        self.run_hook(self.event(), terminal="")
        self.run_hook(self.event(), path="/usr/bin:/bin")
        self.assertFalse(self.record.exists())

    def test_ignores_bad_input(self):
        for event in ["", "not json", "[]", {"session_id": SESSION}, {"transcript_path": TRANSCRIPT},
                      {"session_id": 7, "transcript_path": TRANSCRIPT}]:
            with self.subTest(event=event):
                self.run_hook(event)
        self.assertFalse(self.record.exists())

    def test_stays_quiet_when_hc_fails(self):
        self.hc('echo "no terminal t9"; echo "error" >&2; exit 1\n')
        self.run_hook(self.event())


if __name__ == "__main__":
    unittest.main()
