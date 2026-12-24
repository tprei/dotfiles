import json
import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

TELL = Path(__file__).resolve().parents[1] / ".local" / "bin" / "tern-tell"
FAKE_TERN = """#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path

root = Path(os.environ["FAKE_ROOT"])
scene = json.loads((root / "scene.json").read_text())
args = sys.argv[1:]
if args == ["agents", "--json"]:
    listed = root / "listed"
    if listed.exists() and "second_list" in scene:
        print(scene["second_list"])
        sys.exit(1 if scene["second_list"] else 0)
    listed.touch()
    print(json.dumps(scene["agents"]))
elif args[:2] == ["agents", "wait"]:
    time.sleep(scene.get("wait_sleep", 0))
    if scene.get("wait_exit"):
        sys.exit(scene["wait_exit"])
    print(json.dumps({"state": "idle", "last_message": "the reply"}))
elif args[:3] == ["ctl", "plugins", "run"]:
    (root / "ctl-started").touch()
    time.sleep(scene.get("ctl_sleep", 0))
    if scene.get("plugin_missing"):
        sys.exit("no such action")
    data = Path(os.environ["TERN_CONFIG_DIR"]) / "plugin-data" / "tell"
    for request in (data / "requests").glob("*.json"):
        (root / "sent.json").write_text(request.read_text())
        request.unlink()
        if "reply" in scene:
            (data / "replies" / request.name).write_text(json.dumps(scene["reply"]))
    if scene.get("ctl_fails_late"):
        sys.exit("window went away")
"""
AGENTS = [
    {"pane": 11, "title": "SYNC: Fix sync", "state": "idle"},
    {"pane": 12, "title": "SYNC: Test sync", "state": "waiting_input"},
    {"pane": 13, "title": "ROOM: Split items", "state": "working"},
]


class TernTellTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        tern = self.root / "bin" / "tern"
        tern.parent.mkdir()
        tern.write_text(FAKE_TERN)
        tern.chmod(0o755)
        self.data = self.root / "config" / "plugin-data" / "tell"
        for name in ("requests", "replies"):
            (self.data / name).mkdir(parents=True)
        self.env = {
            **os.environ,
            "PATH": f"{tern.parent}:{os.environ['PATH']}",
            "FAKE_ROOT": str(self.root),
            "TERN_CONFIG_DIR": str(self.root / "config"),
            "TERN_PANE": "13",
        }
        self.env.pop("WSL_DISTRO_NAME", None)

    def set_scene(self, **scene):
        (self.root / "listed").unlink(missing_ok=True)
        (self.root / "scene.json").write_text(json.dumps({"agents": AGENTS, "reply": {"status": "accepted"}, **scene}))

    def tell(self, *args, stdin="", **scene):
        self.set_scene(**scene)
        return subprocess.run([TELL, *args], input=stdin, capture_output=True, text=True, env=self.env, timeout=30, check=False)

    def test_sends_the_text_unchanged_and_reports_the_status(self):
        text = "it's \"ok\" $HOME *\nsecond line é"
        result = self.tell("11", "-", stdin=text)
        self.assertEqual(result.returncode, 0, result.stderr)
        sent = json.loads((self.root / "sent.json").read_text())
        self.assertEqual((sent["pane"], sent["text"]), (11, text))
        self.assertTrue(0 < sent["expires"] - time.time() <= 40)
        self.assertEqual(json.loads(result.stdout), {"pane": 11, "title": "SYNC: Fix sync", "was": "idle", "status": "accepted"})
        self.assertEqual(list(self.data.rglob("*.*")), [])

    def test_finds_an_agent_by_part_of_its_title(self):
        self.assertEqual(json.loads(self.tell("fix SYNC", "hi").stdout)["pane"], 11)

    def test_ambiguous_title_lists_the_matches_and_sends_nothing(self):
        result = self.tell("sync:", "hi")
        self.assertEqual(result.returncode, 1)
        self.assertIn("11  SYNC: Fix sync\n  12  SYNC: Test sync", result.stderr)
        self.assertFalse((self.root / "sent.json").exists())

    def test_refuses_its_own_session_unknown_agents_and_blank_text(self):
        for args, message in ((("13", "hi"), "this session"), (("99", "hi"), "no agent"), (("11", " \n"), "empty")):
            result = self.tell(*args)
            self.assertEqual(result.returncode, 1)
            self.assertIn(message, result.stderr)
        self.assertFalse((self.root / "sent.json").exists())

    def test_undelivered_statuses_fail(self):
        for status in ("draft", "question", "busy", "exited"):
            result = self.tell("--wait", "5", "11", "hi", reply={"status": status})
            self.assertEqual((result.returncode, json.loads(result.stdout)["status"]), (1, status))
            self.assertNotIn("reply", json.loads(result.stdout))

    def test_plugin_error_is_reported(self):
        result = self.tell("11", "hi", reply={"error": "not an agent"})
        self.assertEqual((result.returncode, result.stderr), (1, "tern-tell: not an agent\n"))

    def test_wait_includes_the_reply(self):
        report = json.loads(self.tell("--wait", "5", "11", "hi").stdout)
        self.assertEqual((report["now"], report["reply"]), ("idle", "the reply"))

    def test_wait_stops_at_an_open_question(self):
        result = self.tell("--wait", "20", "12", "hi", wait_sleep=15)
        report = json.loads(result.stdout)
        self.assertEqual((result.returncode, report["now"], report["reply"]), (0, "waiting_input", None))

    def test_failed_wait_still_reports_the_delivery(self):
        scenes = ({"wait_exit": 124}, {"wait_exit": 2}, {"wait_sleep": 9, "second_list": "lost"}, {"wait_sleep": 9, "second_list": ""})
        for scene in scenes:
            with self.subTest(scene):
                started = time.monotonic()
                result = self.tell("--wait", "9", "11", "hi", **scene)
                report = json.loads(result.stdout)
                self.assertEqual((result.returncode, report["status"]), (124, "accepted"))
                self.assertTrue(report["wait_error"])
                self.assertLess(time.monotonic() - started, 5)

    def test_reply_is_used_when_tern_fails_after_sending(self):
        result = self.tell("11", "hi", ctl_fails_late=True)
        self.assertEqual((result.returncode, json.loads(result.stdout)["status"]), (0, "accepted"))

    def test_prompt_taken_without_an_answer_is_uncertain(self):
        self.set_scene()
        scene = json.loads((self.root / "scene.json").read_text())
        del scene["reply"]
        (self.root / "scene.json").write_text(json.dumps(scene))
        result = subprocess.run([TELL, "11", "hi"], capture_output=True, text=True, env=self.env, timeout=30, check=False)
        self.assertEqual((result.returncode, json.loads(result.stdout)["status"]), (3, "uncertain"))

    def test_prompt_the_plugin_never_took_is_withdrawn(self):
        result = self.tell("11", "hi", plugin_missing=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("nothing was sent: no such action", result.stderr)
        self.assertEqual(list(self.data.rglob("*.*")), [])

    def test_terminated_call_leaves_no_prompt_behind(self):
        self.set_scene(ctl_sleep=3)
        call = subprocess.Popen([TELL, "11", "hi"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=self.env)
        deadline = time.monotonic() + 10
        while not (self.root / "ctl-started").exists():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.02)
        call.send_signal(signal.SIGTERM)
        self.assertEqual(call.wait(timeout=10), 143)
        self.assertEqual(list(self.data.rglob("*.*")), [])

    def test_missing_plugin_says_how_to_install_it(self):
        (self.data / "requests").rmdir()
        result = self.tell("11", "hi")
        self.assertEqual(result.returncode, 1)
        self.assertIn("just tern-plugin", result.stderr)


if __name__ == "__main__":
    unittest.main()
