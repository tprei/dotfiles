import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).resolve().parents[2] / "tern" / "agentboard" / "board.py"
LOADER = importlib.machinery.SourceFileLoader("tern_agentboard", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("tern_agentboard", LOADER)
board = importlib.util.module_from_spec(SPEC)
sys.modules["tern_agentboard"] = board
LOADER.exec_module(board)

T0 = "2026-12-23T10:00:00.000Z"
T1 = "2026-12-23T10:01:00.000Z"
T2 = "2026-12-23T10:02:00.000Z"
AT0, AT1, AT2 = 1798020000.0, 1798020060.0, 1798020120.0
NOW = 1798020300.0


def message(at, role, **fields):
    return {"type": "message", "timestamp": at, "message": {"role": role, **fields}}


def user(at=T0, text="Do it"):
    return message(at, "user", content=[{"type": "text", "text": text}])


def says(text, at=T1, stop="stop", **fields):
    return message(at, "assistant", stopReason=stop, content=[{"type": "text", "text": text}], **fields)


def calls(name, call_id="c1", at=T1, **arguments):
    part = {"type": "toolCall", "id": call_id, "name": name, "arguments": arguments}
    return message(at, "assistant", stopReason="toolUse", content=[part])


def result(call_id="c1", at=T2, text="ok"):
    return message(at, "toolResult", toolCallId=call_id, content=[{"type": "text", "text": text}])


def custom(kind, at=T2, **data):
    return {"type": "custom", "customType": kind, "timestamp": at, "data": data}


def skill(name, at=T0):
    return {"type": "custom_message", "customType": "skill-prompt", "timestamp": at, "details": {"name": name}}


def todo(*tasks, at=T1):
    phases = [{"name": phase, "tasks": [{"content": text, "status": state}]} for phase, text, state in tasks]
    return message(at, "toolResult", toolName="todo", toolCallId="t1", content=[], details={"op": "init", "phases": phases})


def write_log(path, *entries):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(entry) + "\n" for entry in entries), encoding="utf-8")
    return path


def status(*entries, working=False, helpers=False):
    found = board.chat_status(board.build_log(entries), pane_working=working, helpers_running=helpers)
    return (found.state, found.text, found.since)


class StateTest(unittest.TestCase):
    def test_no_log_or_no_message_is_starting(self):
        self.assertEqual(board.chat_status(None, pane_working=True, helpers_running=False).state, "starting")
        self.assertEqual(status({"type": "title", "title": "x"}, working=True), ("starting", None, None))

    def test_working_shows_the_newest_intent(self):
        started = custom("tool_execution_start", toolCallId="c1", toolName="bash", intent="Running tests")
        self.assertEqual(status(user(), calls("bash", i="Old"), started), ("working", "Running tests", AT2))
        self.assertEqual(status(user(), calls("bash", i="Reading"), result()), ("working", "Reading", AT1))

    def test_a_new_user_message_drops_the_old_intent(self):
        self.assertEqual(status(user(), calls("bash", i="Old"), result(), user(T2)), ("working", None, AT2))

    def test_an_unanswered_form_is_a_question(self):
        form = "<form><p>Context</p><fieldset><legend>Which\n <b>colour</b>?</legend></fieldset></form>"
        self.assertEqual(status(user(), calls("ask", html=form), working=True), ("question", "Which colour?", AT1))
        heading = "<form><h2>Ship it?</h2><p>Later text</p></form>"
        self.assertEqual(status(user(), calls("ask", html=heading)), ("question", "Ship it?", AT1))
        self.assertEqual(status(user(), calls("ask")), ("question", "Asking you a question", AT1))

    def test_an_answered_or_abandoned_form_is_not_a_question(self):
        self.assertEqual(status(user(), calls("ask", i="Asking"), result())[0], "working")
        self.assertEqual(status(user(), calls("ask", i="Asking"), user(T2)), ("working", None, AT2))

    def test_a_pending_approval_wins_over_everything(self):
        asked = custom("tool_approval_requested", toolCallId="c9", toolName="bash", reason="Force-push")
        self.assertEqual(status(user(), asked, working=True), ("approval", "Force-push", AT2))
        self.assertEqual(status(user(), calls("ask", html="<p>Hi?</p>"), asked)[0], "approval")
        bare = custom("tool_approval_requested", toolCallId="c9", toolName="write")
        self.assertEqual(status(user(), bare), ("approval", "Use write", AT2))
        self.assertEqual(status(user(), calls("write", "c9", i="Saving notes"), bare), ("approval", "Saving notes", AT2))

    def test_an_approval_ends_with_its_answer_or_a_tool_result(self):
        asked = custom("tool_approval_requested", toolCallId="c1", toolName="bash", parentToolCallId="p1")
        self.assertEqual(status(user(), asked, custom("tool_approval_resolved", toolCallId="c1"))[0], "working")
        self.assertEqual(status(user(), asked, result("c1"))[0], "working")
        self.assertEqual(status(user(), asked, result("p1"))[0], "working")
        self.assertEqual(status(user(), asked, result("other"))[0], "approval")

    def test_a_reply_ending_in_a_question_needs_you(self):
        text = "I compared both.\n\n**Should a code expire? Or should it [last](https://x.y)?**"
        self.assertEqual(status(user(), says(text)), ("question", "Or should it last?", AT1))

    def test_a_question_in_the_closing_lines_needs_you(self):
        text = "Done.\n\nQuestions for you:\n- Is yellow right? It avoids red.\n- Should I start with chat? I'd do it first."
        self.assertEqual(status(user(), says(text)), ("question", "Should I start with chat?", AT1))

    def test_a_question_further_up_does_not_need_you(self):
        text = "Why did it fail?\nThe key was old.\nI replaced it.\nTests pass.\nNothing is left."
        self.assertEqual(status(user(), says(text)), ("idle", "Why did it fail?", AT1))

    def test_an_approval_from_an_interrupted_run_ends_with_the_next_message(self):
        asked = custom("tool_approval_requested", at=T1, toolCallId="c1", toolName="bash")
        self.assertEqual(status(user(), asked, user(T1), says("All done.", at=T2)), ("idle", "All done.", AT2))

    def test_clearing_the_chat_drops_its_question(self):
        cleared = {"type": "reset_boundary", "timestamp": T2}
        self.assertEqual(status(user(), says("Ready?"), cleared), ("idle", None, None))
        self.assertEqual(status(user(), says("Ready?"), cleared, user(T2)), ("working", None, AT2))

    def test_a_finished_reply_shows_its_first_line(self):
        self.assertEqual(status(user(), says("\n## Done\n- `a.ts` changed")), ("idle", "Done", AT1))

    def test_an_interrupted_chat_is_stopped(self):
        def interrupted(text):
            return says(text, stop="aborted", errorMessage="Interrupted by user")

        self.assertEqual(status(user(), interrupted("Half")), ("stopped", "Half", AT1))
        self.assertEqual(status(user(), interrupted("Really?")), ("stopped", "Really?", AT1))
        self.assertEqual(status(user(), interrupted(""), helpers=True)[0], "working")

    def test_a_chat_whose_omp_died_has_failed(self):
        reason = "Previous OMP process exited before completing the turn."
        self.assertEqual(status(user(), says("Half", stop="aborted", errorMessage=reason)), ("failed", reason, AT1))
        self.assertEqual(status(user(), says("Half", stop="aborted", errorMessage="Operation aborted"))[0], "idle")

    def test_a_finished_turn_still_works_while_tern_or_a_helper_does(self):
        self.assertEqual(status(user(), says("Ready?"), working=True)[0], "working")
        self.assertEqual(status(user(), says("Waiting for them."), helpers=True)[0], "working")

    def test_a_running_helper_hides_neither_a_question_nor_a_failure(self):
        self.assertEqual(status(user(), says("Ready?"), helpers=True)[0], "question")
        self.assertEqual(status(user(), says("", stop="error"), helpers=True)[0], "failed")

    def test_an_error_shows_its_first_line(self):
        failed = says("", stop="error", errorMessage="Usage limit reached\nretry later")
        self.assertEqual(status(user(), failed), ("failed", "Usage limit reached", AT1))
        self.assertEqual(status(user(), says("", stop="error")), ("failed", "Stopped with an error", AT1))
        self.assertEqual(status(user(), failed, working=True)[0], "working")

    def test_long_text_is_cut(self):
        text = status(user(), says("word " * 100))[1]
        self.assertEqual((len(text), text[-6:]), (160, " word…"))


class LogTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)

    def test_a_missing_log_is_none(self):
        self.assertIsNone(board.read_log(self.root / "gone.jsonl"))

    def test_the_tail_grows_past_a_huge_line(self):
        path = write_log(self.root / "a.jsonl", user(), calls("bash", i="Reading"), result(text="x" * 3_000_000))
        found = board.chat_status(board.read_log(path), pane_working=False, helpers_running=False)
        self.assertEqual((found.state, found.text), ("working", "Reading"))

    def test_broken_and_foreign_lines_are_skipped(self):
        path = write_log(self.root / "a.jsonl", user(), says("Done"))
        with path.open("ab") as handle:
            handle.write(b'[1]\n\xff\xfe\n{"type":"message","mess')
        self.assertEqual(board.chat_status(board.read_log(path), pane_working=False, helpers_running=False).text, "Done")

    def test_only_running_helpers_are_listed_oldest_first(self):
        folder = self.root / "s"
        paths = [
            write_log(folder / "Late.jsonl", user(), calls("bash", i="Testing", at=T2)),
            write_log(folder / "Early.jsonl", user(), calls("read", i="Reading")),
            write_log(folder / "Done.jsonl", user(), says("ok")),
            write_log(folder / "Exited.jsonl", user(), calls("bash"), custom("session_exit")),
            write_log(folder / "Stale.jsonl", user(), calls("bash")),
        ]
        for name in ("__advisor", "changes", "2026-12-23T11-21-05-315Z_01a2a2a2"):
            write_log(folder / f"{name}.jsonl", user())
        for path in paths:
            os.utime(path, (NOW, NOW))
        os.utime(paths[-1], (NOW - 3601, NOW - 3601))
        logs = board.subagent_logs(self.root / "s.jsonl")
        self.assertEqual([path.stem for path in logs], ["Done", "Early", "Exited", "Late", "Stale"])
        self.assertEqual(board.running_helpers([folder / "Gone.jsonl"], NOW, None), [])
        self.assertEqual([helper["name"] for helper in board.running_helpers(logs, NOW, AT1 + 1)], ["Late"])
        self.assertEqual(
            board.running_helpers(logs, NOW, None),
            [
                {"name": "Early", "text": "Reading", "since": AT1},
                {"name": "Late", "text": "Testing", "since": AT2},
            ],
        )

    def test_reads_when_the_chat_was_created_or_forked(self):
        header = {"type": "session", "timestamp": T1, "forkTrigger": "fork"}
        self.assertEqual(board.created_at(write_log(self.root / "a.jsonl", {"type": "title"}, header, user())), AT1)
        self.assertIsNone(board.created_at(write_log(self.root / "b.jsonl", user())))
        self.assertIsNone(board.created_at(self.root / "gone.jsonl"))


class TitleTest(unittest.TestCase):
    def test_icons_and_lone_surrogates_are_dropped(self):
        self.assertEqual(board.split_title("\udb80\udea9 \U000f062c ROOM: Split modes"), ("ROOM", "Split modes"))
        self.assertEqual(board.split_title("\U000f01a7 3D: Create assets"), ("3D", "Create assets"))

    def test_a_title_without_a_tag_stays_whole(self):
        self.assertEqual(board.split_title("Fix login: Safari"), (None, "Fix login: Safari"))
        self.assertEqual(board.split_title("[2/5] É isso"), (None, "[2/5] É isso"))
        self.assertEqual(board.split_title(""), (None, ""))


class ScanTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.log = Path(self.folder.name) / "a.jsonl"

    def test_finds_prs_only_in_the_output_of_commands_that_open_them(self):
        write_log(
            self.log,
            calls("bash", "c1", command="cd x && gh pr create --fill"),
            result("c1", text="https://github.com/o/r/pull/7"),
            calls("bash", "c2", command="gt stack submit"),
            result("c2", text="https://app.graphite.dev/github/pr/o/r/8 created"),
            calls("bash", "c3", command="gh pr view 9"),
            result("c3", text="https://github.com/o/r/pull/9"),
        )
        self.assertEqual(board.scan_log(self.log, None)["prs"], [["o/r", 7], ["o/r", 8]])

    def test_reads_on_from_the_last_complete_line(self):
        write_log(self.log, calls("bash", "c1", command="gt submit"))
        first = board.scan_log(self.log, None)
        self.assertEqual((first["pending"], first["prs"]), (["c1"], []))
        line = json.dumps(result("c1", text="https://github.com/o/r/pull/7")).encode()
        with self.log.open("ab") as handle:
            handle.write(line[:40])
        self.assertEqual(board.scan_log(self.log, first), first)
        with self.log.open("ab") as handle:
            handle.write(line[40:] + b"\n")
        second = board.scan_log(self.log, first)
        self.assertEqual((second["pending"], second["prs"]), ([], [["o/r", 7]]))

    def test_starts_over_when_the_log_shrank(self):
        write_log(self.log, user())
        known = {"offset": 10**9, "pending": ["z"], "prs": [["o/r", 1]], "lead": True, "tasks": ["Old"]}
        found = board.scan_log(self.log, known)
        self.assertEqual((found["pending"], found["prs"], found["lead"], found["tasks"]), ([], [], False, []))

    def test_reads_an_entry_from_an_older_board_again(self):
        write_log(self.log, skill("lead"), todo(("Now", "Expire codes", "pending")))
        known = {"offset": self.log.stat().st_size, "pending": [], "prs": []}
        found = board.scan_log(self.log, known)
        self.assertEqual((found["lead"], found["tasks"]), (True, ["Expire codes"]))

    def test_only_the_lead_skill_makes_a_lead(self):
        write_log(self.log, skill("review"), user())
        self.assertIs(board.scan_log(self.log, None)["lead"], False)
        write_log(self.log, skill("lead"), user())
        self.assertIs(board.scan_log(self.log, None)["lead"], True)

    def test_tasks_are_the_open_ones_of_the_newest_list(self):
        first = todo(("Now", "A", "completed"), ("Now", "B", "in_progress"), ("Later", "C", "abandoned"), ("Later", "D", "pending"))
        write_log(self.log, skill("lead"), first)
        found = board.scan_log(self.log, None)
        self.assertEqual(found["tasks"], ["B", "D"])
        failed = message(T2, "toolResult", toolName="todo", toolCallId="t2", content=[], isError=True)
        with self.log.open("a") as handle:
            handle.write(json.dumps(failed) + "\n" + json.dumps(user(T2, "todo")) + "\n")
        found = board.scan_log(self.log, found)
        self.assertEqual((found["lead"], found["tasks"]), (True, ["B", "D"]))
        with self.log.open("a") as handle:
            handle.write(json.dumps(todo(*(("Now", name, "pending") for name in "EFGHIJ"))) + "\n")
        self.assertEqual(board.scan_log(self.log, found)["tasks"], ["E", "F", "G", "H", "I"])

    def test_the_users_own_todo_edits_count(self):
        phases = [{"name": "Tasks", "tasks": [{"content": "A", "status": "completed"}, {"content": "B", "status": "pending"}]}]
        write_log(self.log, skill("lead"), todo(("Now", "A", "pending")), custom("user_todo_edit", phases=phases))
        self.assertEqual(board.scan_log(self.log, None)["tasks"], ["B"])

    def test_clearing_the_chat_ends_the_lead_but_keeps_its_prs(self):
        opened = [calls("bash", "c1", command="gh pr create"), result("c1", text="https://github.com/o/r/pull/7")]
        cleared = {"type": "reset_boundary", "timestamp": T2}
        write_log(self.log, skill("lead"), todo(("Now", "A", "pending")), *opened, cleared)
        found = board.scan_log(self.log, None)
        self.assertEqual((found["lead"], found["tasks"], found["prs"]), (False, [], [["o/r", 7]]))


class SnapshotTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)
        self.data = self.root / "data"
        self.panes = []
        self.sessions = []

    def add(self, pane, folder, cwd="/repo", working=True, log=()):
        path = write_log(self.root / f"{pane}.jsonl", *log)
        self.panes.append(
            {"pane": pane, "title": f"T{pane}: Task", "cwd": cwd, "working": working, "omp_session_file": str(path)}
        )
        self.sessions.append({"id": 700 + pane, "name": folder, "tabs": [{"blocks": [{"id": pane}, {"id": 9000 + pane}]}]})
        return path

    def snapshot(self):
        with mock.patch.object(board, "inspect", return_value={"panes": self.panes, "sessions": self.sessions}):
            return board.snapshot(self.data, NOW)

    def cache(self, prs, cwds=None, error=None):
        repos = {
            "o/r": [
                {"number": number, "title": f"PR {number}", "url": f"https://github.com/o/r/pull/{number}", "head": head, "state": "ready"}
                for number, head in prs
            ]
        }
        board.save_json(self.data / "prs.json", {"repos": repos, "cwds": cwds or {}, "error": error})

    def opened(self, number):
        return [
            user(),
            calls("bash", command="gh pr create"),
            result(text=f"https://github.com/o/r/pull/{number}"),
        ]

    def test_folders_with_the_same_name_are_one_epic_and_plain_shells_are_left_out(self):
        self.add(1, "rooms", log=[user()])
        self.add(2, "codes", log=[user()])
        self.add(3, "rooms", log=[user()])
        self.panes.append({"pane": 9001, "title": "zsh", "cwd": "/", "working": False, "omp_session_file": None})
        found = self.snapshot()
        self.assertEqual(
            [(epic["key"], epic["name"], [chat["key"] for chat in epic["chats"]]) for epic in found["epics"]],
            [("epic-1", "rooms", ["chat-1", "chat-3"]), ("epic-2", "codes", ["chat-2"])],
        )
        self.assertEqual((found["now"], found["other_prs"], found["prs_error"]), (1798020300, [], None))

    def test_a_chat_links_to_its_session_on_this_host(self):
        path = self.add(4294967299, "rooms", log=[user()])
        with mock.patch.object(board.socket, "gethostname", return_value="mini.local"):
            link = self.snapshot()["epics"][0]["chats"][0]["link"]
        self.assertEqual(
            parse_qs(urlsplit(link).query),
            {"v": ["1"], "pane": ["4294967299"], "session": [str(path)], "host": ["mini"]},
        )
        self.assertEqual(
            board.chat_link(3, Path("/s/a b&c.jsonl"), "mini"),
            "tern://omp?v=1&pane=3&session=%2Fs%2Fa%20b%26c.jsonl&host=mini",
        )

    def test_prs_go_to_the_epic_that_opened_or_checked_them_out(self):
        self.add(1, "rooms", log=self.opened(5))
        path = self.add(2, "codes", cwd="/codes", log=[user()])
        write_log(path.with_suffix("") / "Builder.jsonl", *self.opened(6))
        self.add(3, "late", log=self.opened(5))
        self.cache([(5, "a"), (6, "b"), (7, "codes-ui"), (8, "z"), (9, "y")], {"/codes": {"repo": "o/r", "branch": "codes-ui"}})
        found = self.snapshot()
        self.assertEqual([[pr["number"] for pr in epic["prs"]] for epic in found["epics"]], [[5], [7, 6], []])
        self.assertEqual([(group["key"], group["repo"], [pr["number"] for pr in group["prs"]]) for group in found["other_prs"]], [("repo-1", "o/r", [9, 8])])
        self.assertEqual(
            found["epics"][0]["prs"][0],
            {"key": "pr-o-r-5", "repo": "o/r", "number": 5, "title": "PR 5", "url": "https://github.com/o/r/pull/5", "state": "ready"},
        )

    def test_the_lead_comes_first_with_its_tasks(self):
        other = self.add(1, "rooms", cwd="/a", log=[user()])
        write_log(other.with_suffix("") / "Helper.jsonl", skill("lead"), todo(("Now", "Not this", "pending")), says("ok"))
        lead = self.add(2, "rooms", cwd="/b", log=[skill("lead"), user(), todo(("Now", "Expire codes", "pending"))])
        self.add(3, "rooms", cwd="/c", log=[skill("lead"), todo(("Now", "Second lead", "pending"))])
        self.add(4, "codes", log=[user()])
        rooms, codes = self.snapshot()["epics"]
        self.assertEqual([chat["key"] for chat in rooms["chats"]], ["chat-2", "chat-1", "chat-3"])
        self.assertEqual((rooms["lead"], rooms["tasks"]), ("chat-2", ["Expire codes"]))
        self.assertEqual((rooms["chats"][0]["cwd"], rooms["chats"][0]["session"]), ("/b", str(lead)))
        self.assertEqual((codes["lead"], codes["tasks"]), (None, []))

    def test_a_lead_starts_in_the_first_directory_that_still_exists(self):
        here = str(self.root)
        self.add(1, "rooms", cwd=f"{here}/removed", log=[user()])
        self.add(2, "rooms", cwd=here, log=[user()])
        self.add(3, "codes", cwd=f"{here}/removed", log=[user()])
        found = [(epic["folder"], epic["cwd"]) for epic in self.snapshot()["epics"]]
        self.assertEqual(found, [("701", here), ("703", None)])

    def test_a_merged_pr_disappears(self):
        self.add(1, "rooms", log=self.opened(5))
        self.cache([])
        self.assertEqual(self.snapshot()["epics"][0]["prs"], [])

    def test_a_closed_chat_leaves_the_scan_cache(self):
        self.add(1, "rooms", log=self.opened(5))
        self.snapshot()
        self.assertEqual(list(json.loads((self.data / "scan.json").read_text())), [str(self.root / "1.jsonl")])
        self.panes, self.sessions = [], []
        self.assertEqual(self.snapshot()["epics"], [])
        self.assertEqual((self.data / "scan.json").read_text(), "{}")

    def run_command(self, name, tern=None, **variables):
        shell = self.root / "bin"
        shell.mkdir(exist_ok=True)
        inspected = self.root / "inspect.json"
        inspected.write_text(json.dumps({"panes": self.panes, "sessions": self.sessions}))
        (shell / "tern").write_text(f"#!/bin/sh\n{tern or f'cat {inspected}'}\n")
        (shell / "tern").chmod(0o755)
        env = {key: value for key, value in os.environ.items() if not key.startswith("TERN_")}
        env.update(PATH=f"{shell}:{os.environ['PATH']}", HOME=str(self.root), **variables)
        return subprocess.run([sys.executable, str(SCRIPT), name], env=env, capture_output=True, encoding="utf-8", check=False)

    def test_the_command_prints_utf8_for_a_broken_title(self):
        self.add(1, "rooms", log=[user()])
        self.panes[0]["title"] = "\udb80\udea9 ROOM: Usuário \udc80"
        done = self.run_command("snapshot", TERN_PLUGIN_DATA=str(self.data))
        self.assertEqual(json.loads(done.stdout)["epics"][0]["chats"][0]["title"], "Usuário ?")

    def test_the_command_fails_with_terns_message(self):
        done = self.run_command("snapshot", tern="echo 'no daemon is running' >&2\nexit 1", TERN_PLUGIN_DATA=str(self.data))
        self.assertEqual((done.returncode, done.stdout, done.stderr), (1, "", "no daemon is running\n"))

    def test_a_chat_can_read_its_own_epic(self):
        self.add(1, "codes", log=[skill("lead"), todo(("Now", "Expire codes", "pending"))])
        self.add(3, "idle", log=[user()])
        self.add(2, "rooms", working=False, log=[user(), says("Pronto, é isso.")])
        self.data = self.root / ".local/state/tern/plugin-data/agentboard"
        self.cache([(7, "main")], {"/repo": {"repo": "o/r", "branch": "main"}})
        done = self.run_command("epic", TERN_PANE="2")
        found = json.loads(done.stdout)
        self.assertEqual((done.returncode, found["name"], [chat["text"] for chat in found["chats"]]), (0, "rooms", ["Pronto, é isso."]))
        self.assertEqual(found["other_epics"], [{"name": "codes", "tasks": ["Expire codes"]}])

    def test_a_chat_outside_tern_has_no_epic(self):
        self.add(1, "codes", log=[user()])
        for variables in ({}, {"TERN_PANE": "99"}):
            with self.subTest(variables):
                done = self.run_command("epic", **variables)
                self.assertEqual((done.returncode, done.stdout, done.stderr), (1, "", "This chat is not in a Tern folder\n"))


class PullRequestTest(unittest.TestCase):
    def test_every_state(self):
        def check(conclusion, state="COMPLETED"):
            return {"__typename": "CheckRun", "status": state, "conclusion": conclusion}

        def pull(*checks, draft=False, review=""):
            return {"isDraft": draft, "reviewDecision": review, "statusCheckRollup": list(checks)}

        passed, failed = check("SUCCESS"), check("FAILURE")
        waiting = check("", "IN_PROGRESS")
        self.assertEqual(board.pr_state(pull(failed, draft=True)), "draft")
        self.assertEqual(board.pr_state(pull(passed, failed, waiting, review="CHANGES_REQUESTED")), "failing")
        self.assertEqual(board.pr_state(pull(passed, waiting, review="CHANGES_REQUESTED")), "changes")
        self.assertEqual(board.pr_state(pull(passed, waiting)), "running")
        self.assertEqual(board.pr_state(pull(passed, check("CANCELLED"))), "ready")
        self.assertEqual(board.pr_state(pull()), "ready")
        self.assertEqual(board.pr_state(pull({"__typename": "StatusContext", "state": "PENDING"})), "running")
        self.assertEqual(board.pr_state(pull({"__typename": "StatusContext", "state": "ERROR"})), "failing")

    def test_finds_the_repo_for_both_remote_forms(self):
        for remote in ("git@github.com:o/my.app.git", "https://github.com/o/my.app", "ssh://git@github.com/o/my.app.git"):
            with self.subTest(remote), mock.patch.object(board, "git_output", side_effect=[remote, "main"]):
                self.assertEqual(board.checkout_of("/x"), {"repo": "o/my.app", "branch": "main"})
        with mock.patch.object(board, "git_output", return_value=None):
            self.assertIsNone(board.checkout_of("/x"))

    def test_a_failed_repo_keeps_its_old_prs_and_says_so(self):
        old = {"number": 1, "title": "Old", "url": "u", "head": "h", "state": "ready"}
        new = {"number": 2, "title": "New", "url": "u", "head": "h", "state": "draft"}
        panes = [({"name": "a"}, {"cwd": "/a"}), ({"name": "b"}, {"cwd": "/b"})]
        checkouts = {"/a": {"repo": "o/a", "branch": "main"}, "/b": {"repo": "o/b", "branch": None}}
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder)
            board.save_json(data / "prs.json", {"repos": {"o/a": [old], "o/b": [old]}, "cwds": {}, "error": None})
            with (
                mock.patch.object(board, "inspect", return_value={}),
                mock.patch.object(board, "chat_panes", return_value=panes),
                mock.patch.object(board, "checkout_of", side_effect=checkouts.get),
                mock.patch.object(board, "list_prs", side_effect={"o/a": None, "o/b": [new]}.get),
            ):
                board.refresh_prs(data)
            self.assertEqual(
                json.loads((data / "prs.json").read_text()),
                {"repos": {"o/a": [old], "o/b": [new]}, "cwds": checkouts, "error": "Couldn't refresh pull requests"},
            )


if __name__ == "__main__":
    unittest.main()
