import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True
SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "mods" / "claude-reader" / "transcript.py"
spec = importlib.util.spec_from_file_location("transcript", SCRIPT)
transcript = importlib.util.module_from_spec(spec)
spec.loader.exec_module(transcript)


def line(obj):
    return json.dumps(obj) + "\n"


def user(text, uuid="u1", **extra):
    return {"type": "user", "uuid": uuid, "timestamp": "t", "message": {"role": "user", "content": text}, **extra}


def assistant(blocks, uuid="a1", **extra):
    return {"type": "assistant", "uuid": uuid, "timestamp": "t", "message": {"role": "assistant", "content": blocks}, **extra}


class TranscriptTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "s.jsonl")

    def tearDown(self):
        self.dir.cleanup()

    def write(self, *objs, mode="w"):
        with open(self.path, mode) as handle:
            for obj in objs:
                handle.write(obj if isinstance(obj, str) else line(obj))

    def test_reads_displayable_entries(self):
        self.write(
            {"type": "permission-mode", "permissionMode": "auto"},
            user("Fix the table"),
            assistant([
                {"type": "thinking", "thinking": "hidden"},
                {"type": "text", "text": "| a | b |\n|---|---|\n| 1 | 2 |"},
                {"type": "tool_use", "name": "Bash", "input": {"command": "ls -la", "description": "List files"}},
            ]),
            user([{"type": "tool_result", "tool_use_id": "x", "content": "huge output"}], uuid="u2"),
            {"type": "attachment", "uuid": "z"},
        )
        result = transcript.read(self.path, 0)
        kinds = [(e["k"], e.get("text") or e.get("summary")) for e in result["entries"]]
        self.assertEqual(kinds, [
            ("user", "Fix the table"),
            ("text", "| a | b |\n|---|---|\n| 1 | 2 |"),
            ("tool", "List files"),
        ])
        self.assertEqual(result["entries"][1]["id"], "a1:1")
        self.assertEqual(result["offset"], os.path.getsize(self.path))

    def test_skips_sidechain_meta_and_garbage(self):
        self.write(
            user("side", isSidechain=True),
            user("<local-command-caveat>Caveat</local-command-caveat>", uuid="u2"),
            user("skill text", uuid="u3", isMeta=True),
            "not json\n",
            line({"type": "assistant", "message": "not a dict"}),
            line({"type": "assistant", "message": {"content": [None, 3, {"type": "mystery"}]}}),
            "[1, 2]\n",
        )
        self.assertEqual(transcript.read(self.path, 0)["entries"], [])

    def test_commands_and_local_output(self):
        self.write(
            user("<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>"),
            user("<local-command-stdout>Set model</local-command-stdout>", uuid="u2"),
            user("hi <system-reminder>secret</system-reminder>", uuid="u3"),
        )
        entries = transcript.read(self.path, 0)["entries"]
        self.assertEqual([(e["k"], e["text"]) for e in entries], [("user", "/model opus"), ("note", "Set model"), ("user", "hi")])

    def test_notifications_and_shell_commands(self):
        self.write(
            user("<task-notification>\n<task-id>k</task-id>\n<summary>Task k completed.</summary>\n<result>big</result>"),
            user('Another Claude session sent a message:\n<teammate-message teammate_id="w-claude" color="orange" summary="Ask first">\nBody\n</teammate-message>\n\nBoilerplate', uuid="u2"),
            user('<teammate-message teammate_id="labeler">\nFirst line\nmore', uuid="u3"),
            user('<teammate-message teammate_id="w-sidebar">\n{"type":"idle_notification","from":"w-sidebar"}\n</teammate-message>', uuid="u6"),
            user('<teammate-message teammate_id="w-hub">\n{"type":"shutdown_response","summary":"Done"}\n</teammate-message>', uuid="u7"),
            user("<bash-input>ls</bash-input>", uuid="u4"),
            user("<bash-stdout>a\nb</bash-stdout><bash-stderr></bash-stderr>", uuid="u5"),
        )
        entries = transcript.read(self.path, 0)["entries"]
        self.assertEqual([(e["k"], e["text"]) for e in entries], [
            ("note", "Task k completed."),
            ("note", "Message from w-claude: Ask first"),
            ("note", "Message from labeler: First line"),
            ("note", "Message from w-hub: Done"),
            ("user", "! ls"),
            ("note", "a\nb"),
        ])

    def item(self, item, ts="t"):
        return {"type": "event_msg", "timestamp": ts, "payload": {"type": "item_completed", "turn_id": "x", "item": item}}

    def test_reads_codex_rollouts(self):
        self.write(
            {"type": "session_meta", "payload": {"id": "s1", "cwd": "/repo"}},
            {"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "AGENTS.md"}]}},
            self.item({"type": "UserMessage", "id": "u1", "content": [{"type": "text", "text": "Fix it"}, {"type": "image"}]}),
            self.item({"type": "Reasoning", "id": "r1", "summary_text": [], "raw_content": []}),
            self.item({"type": "AgentMessage", "id": "a1", "phase": "commentary", "content": [{"type": "Text", "text": "Looking."}]}),
            self.item({"type": "CommandExecution", "id": "c1", "command": ["/usr/bin/bash", "-lc", "nl -ba a.rb"],
                       "parsed_cmd": [{"type": "read", "cmd": "nl -ba a.rb", "name": "a.rb", "path": "/repo/a.rb"}],
                       "status": "completed", "exit_code": 0, "aggregated_output": "1\tx\n"}),
            self.item({"type": "CommandExecution", "id": "c2", "command": ["/usr/bin/bash", "-lc", "rake test"],
                       "parsed_cmd": [{"type": "unknown", "cmd": "rake test"}], "exit_code": 1,
                       "aggregated_output": "\n".join(str(n) for n in range(60))}),
            self.item({"type": "McpToolCall", "id": "m1", "server": "docs", "tool": "search", "arguments": {"query": "x"},
                       "result": {"content": [{"type": "text", "text": "found"}]}}),
            self.item({"type": "FileChange", "id": "f1", "changes": {
                "/repo/a.rb": {"type": "update", "unified_diff": "@@ -1 +1 @@\n-a\n+b\n"},
                "/repo/new.md": {"type": "add", "content": "hi\nthere"}}}),
            self.item({"type": "SubAgentActivity", "id": "s1", "kind": "started", "agent_path": "/root/review"}),
            self.item({"type": "CollabAgentToolCall", "id": "w1", "tool": "wait"}),
            self.item({"type": "Mystery", "id": "z1"}),
            self.item({"type": "AgentMessage", "content": [{"type": "Text", "text": "no id"}]}),
            {"type": "event_msg", "payload": {"type": "token_count"}},
            self.item({"type": "AgentMessage", "id": "a2", "phase": "final_answer", "content": [{"type": "Text", "text": "Done."}]}),
        )
        entries = transcript.read(self.path, 0, "codex")["entries"]
        self.assertEqual([(e["k"], e.get("name"), e.get("text") or e.get("summary")) for e in entries], [
            ("user", None, "Fix it\n\n[image]"),
            ("text", None, "Looking."),
            ("tool", "Read", "/repo/a.rb"),
            ("tool", "Run", "rake test (exit 1)"),
            ("tool", "docs.search", '{"query": "x"}'),
            ("text", None, "```diff\n# /repo/a.rb\n@@ -1 +1 @@\n-a\n+b\n```\n\n```diff\n# /repo/new.md\n+hi\n+there\n```"),
            ("note", None, "Subagent /root/review started"),
            ("tool", "Agent", "wait"),
            ("text", None, "Done."),
        ])
        self.assertEqual(entries[2]["detail"], "1\tx")
        self.assertEqual(entries[3]["detail"].split("\n")[-1], "… 20 more lines")
        self.assertEqual(entries[4]["detail"], "found")
        self.assertEqual(entries[0]["id"], "u1:0")
        self.assertEqual(transcript.read(self.path, 0, "codex")["links"], [])

    def test_latest_codex_matches_cwd_and_skips_subagents(self):
        home = self.dir.name
        day = os.path.join(home, ".codex", "sessions", "2026", "12", "11")
        os.makedirs(day)

        def rollout(name, meta, age):
            path = os.path.join(day, "rollout-%s.jsonl" % name)
            pathlib.Path(path).write_text(json.dumps({"type": "session_meta", "payload": meta}) + "\n")
            os.utime(path, (time.time() - age, time.time() - age))
            return path

        main = rollout("main", {"cwd": "/home/me/app", "thread_source": "user", "source": "cli"}, 30)
        rollout("sub", {"cwd": "/home/me/app", "thread_source": "subagent",
                        "source": {"subagent": {"thread_spawn": {"parent_thread_id": "x"}}}}, 10)
        rollout("other", {"cwd": "/elsewhere"}, 5)
        pathlib.Path(os.path.join(day, "rollout-broken.jsonl")).write_text("not json\n")
        previous = os.environ.get("HOME")
        os.environ["HOME"] = home
        try:
            self.assertEqual(transcript.latest_codex("/home/me/app")["path"], main)
            self.assertIsNone(transcript.latest_codex("/nowhere")["path"])
        finally:
            os.environ["HOME"] = previous

    def test_links_follow_parents(self):
        self.write(
            {"type": "permission-mode"},
            user("one", uuid="u1", parentUuid=None),
            assistant([{"type": "text", "text": "a"}], uuid="a1", parentUuid="u1"),
            user("side", uuid="s1", parentUuid="a1", isSidechain=True),
            {"type": "attachment", "uuid": "at1", "parentUuid": "a1"},
            {"type": "file-history-snapshot", "uuid": "f1"},
        )
        self.assertEqual(transcript.read(self.path, 0)["links"], [["u1", None], ["a1", "u1"], ["at1", "a1"]])

    def test_incremental_reads_stop_at_partial_lines(self):
        self.write(user("one"))
        first = transcript.read(self.path, 0)
        self.write(line(assistant([{"type": "text", "text": "two"}])) + '{"type": "user", "mess', mode="a")
        second = transcript.read(self.path, first["offset"])
        self.assertEqual([e["text"] for e in second["entries"]], ["two"])
        self.assertFalse(second["reset"])
        self.write('age": {"content": "three"}, "uuid": "u9"}\n', mode="a")
        third = transcript.read(self.path, second["offset"])
        self.assertEqual([e["text"] for e in third["entries"]], ["three"])

    def test_offset_past_end_restarts(self):
        self.write(user("one"))
        result = transcript.read(self.path, 10_000)
        self.assertTrue(result["reset"])
        self.assertEqual([e["text"] for e in result["entries"]], ["one"])

    def test_tool_summary_falls_back(self):
        self.assertEqual(transcript.tool_summary({"file_path": "/a/b.py"}), "/a/b.py")
        self.assertEqual(transcript.tool_summary({"other": "  x\n y "}), "x y")
        self.assertEqual(transcript.tool_summary({"n": 1}), "")
        self.assertEqual(transcript.tool_summary(None), "")
        self.assertTrue(transcript.tool_summary({"command": "x" * 500}).endswith("…"))

    def test_latest_picks_newest_file(self):
        home = self.dir.name
        cwd = "/Users/me/my.repo"
        folder = os.path.join(home, ".claude", "projects", "-Users-me-my-repo")
        os.makedirs(folder)
        old, new = os.path.join(folder, "old.jsonl"), os.path.join(folder, "new.jsonl")
        for path in (old, new):
            pathlib.Path(path).write_text("")
        os.utime(old, (time.time() - 100, time.time() - 100))
        previous = os.environ.get("HOME")
        os.environ["HOME"] = home
        try:
            self.assertEqual(transcript.latest(cwd)["path"], new)
            self.assertIsNone(transcript.latest("/nowhere")["path"])
        finally:
            os.environ["HOME"] = previous


if __name__ == "__main__":
    unittest.main()
