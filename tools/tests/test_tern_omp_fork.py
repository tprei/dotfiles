import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from collections import namedtuple
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).resolve().parents[2] / "tern" / "workspace" / "fork.py"
LOADER = importlib.machinery.SourceFileLoader("tern_omp_fork", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("tern_omp_fork", LOADER)
tern_omp_fork = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(tern_omp_fork)

DEFAULT_ENV = {"TERN_PANE": "9", "PATH": "/usr/bin:/bin"}
Outcome = namedtuple("Outcome", "status stderr events runs")


def listing(*trees):
    return {"sessions": [{"tabs": [{"splits": tree} for tree in trees]}]}


def row(a, b):
    return {"Split": {"axis": "Row", "a": a, "b": b}}


def column(a, b):
    return {"Split": {"axis": "Column", "a": a, "b": b}}


def leaf(pane):
    return {"Leaf": pane}


def inspection(*entries):
    return {"panes": list(entries)}


def entry(pane, **fields):
    return {"pane": pane, **fields}


def completed(command, stdout="", returncode=0, stderr=""):
    return subprocess.CompletedProcess(command, returncode, stdout=stdout, stderr=stderr)


def answers(listing_doc, inspection_doc):
    documents = {"ls": listing_doc, "inspect": inspection_doc}

    def run(command, **kwargs):
        if command[1] == "move":
            return completed(command)
        return completed(command, stdout=json.dumps(documents[command[1]]))

    return run


def recorder(events, kind, error):
    def record(*args):
        events.append((kind, *args))
        if error is not None:
            raise error

    return record


class OriginTests(unittest.TestCase):
    def test_right_split_origin_is_the_a_leaf(self):
        self.assertEqual(tern_omp_fork.origin_pane(listing(row(leaf(5), leaf(9))), 9), 5)

    def test_fork_nested_under_a_column_split_is_found(self):
        tree = column(leaf(3), row(leaf(5), leaf(9)))
        self.assertEqual(tern_omp_fork.origin_pane(listing(tree), 9), 5)

    def test_origin_is_found_in_any_tab(self):
        self.assertEqual(tern_omp_fork.origin_pane(listing(leaf(1), row(leaf(5), leaf(9))), 9), 5)

    def test_own_pane_on_the_left_of_a_split_is_not_a_fork(self):
        with self.assertRaises(tern_omp_fork.ForkError):
            tern_omp_fork.origin_pane(listing(row(leaf(9), leaf(5))), 9)

    def test_column_split_is_not_a_fork(self):
        with self.assertRaises(tern_omp_fork.ForkError):
            tern_omp_fork.origin_pane(listing(column(leaf(5), leaf(9))), 9)

    def test_origin_must_be_a_leaf(self):
        with self.assertRaises(tern_omp_fork.ForkError):
            tern_omp_fork.origin_pane(listing(row(column(leaf(5), leaf(6)), leaf(9))), 9)

    def test_pane_outside_every_split_is_rejected(self):
        with self.assertRaises(tern_omp_fork.ForkError):
            tern_omp_fork.origin_pane(listing(row(leaf(5), leaf(6))), 9)


class ForkTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.session = os.path.join(directory.name, "session.jsonl")
        self.missing = os.path.join(directory.name, "gone.jsonl")
        Path(self.session).touch()

    def fork(self, run, environ=DEFAULT_ENV, chdir_error=None, exec_error=None):
        events = []
        stderr = io.StringIO()

        def record_tern(command, **kwargs):
            if command[1] == "move":
                events.append(("move", *command[2:]))
            return run(command, **kwargs)

        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.dict(os.environ, environ, clear=True))
            tern = stack.enter_context(mock.patch("subprocess.run", side_effect=record_tern))
            stack.enter_context(mock.patch("os.chdir", side_effect=recorder(events, "chdir", chdir_error)))
            stack.enter_context(mock.patch("os.execvp", side_effect=recorder(events, "exec", exec_error)))
            stack.enter_context(contextlib.redirect_stderr(stderr))
            status = tern_omp_fork.main([])
        return Outcome(status, stderr.getvalue(), events, tern.call_args_list)

    def test_execs_the_origin_session_from_the_origin_directory(self):
        outcome = self.fork(
            answers(
                listing(row(leaf(5), leaf(9))),
                inspection(entry(5, omp_session_file=self.session, cwd="/home/me/app")),
            )
        )
        self.assertEqual(outcome.stderr, "")
        self.assertEqual(
            outcome.events,
            [
                ("chdir", "/home/me/app"),
                ("move", "9", "new-tab"),
                ("exec", "omp", ["omp", "--fork", self.session]),
            ],
        )

    def test_origin_without_a_cwd_keeps_the_current_directory(self):
        outcome = self.fork(
            answers(listing(row(leaf(5), leaf(9))), inspection(entry(5, omp_session_file=self.session)))
        )
        self.assertEqual(outcome.stderr, "")
        self.assertEqual(
            outcome.events,
            [("move", "9", "new-tab"), ("exec", "omp", ["omp", "--fork", self.session])],
        )

    def test_tern_calls_drop_window_identity_and_keep_the_pane(self):
        environ = {
            "TERN_PANE": "9",
            "TERN_PANE_SOCKET": "/run/pane.sock",
            "TERN_WINDOW_KEY": "window-key",
            "TERN_WINDOW_SOCKET": "/run/window.sock",
            "TERN_DAEMON_SOCKET": "/run/daemon.sock",
            "PATH": "/usr/bin:/bin",
        }
        outcome = self.fork(
            answers(listing(row(leaf(5), leaf(9))), inspection(entry(5, omp_session_file=self.session))),
            environ=environ,
        )
        self.assertEqual(
            [call.args[0] for call in outcome.runs],
            [
                ["tern", "ls", "--json"],
                ["tern", "inspect", "--json"],
                ["tern", "move", "9", "new-tab"],
            ],
        )
        for call in outcome.runs:
            self.assertEqual(
                call.kwargs["env"],
                {"TERN_PANE": "9", "TERN_DAEMON_SOCKET": "/run/daemon.sock", "PATH": "/usr/bin:/bin"},
            )

    def test_pane_identity_must_be_a_pane_id(self):
        cases = (
            (
                {"PATH": "/usr/bin:/bin"},
                "tern-omp-fork: TERN_PANE is not set; run tern-omp-fork inside a Tern pane\n",
            ),
            ({"TERN_PANE": "nine"}, "tern-omp-fork: TERN_PANE is not a pane id: 'nine'\n"),
        )
        for environ, expected in cases:
            with self.subTest(environ=environ):
                outcome = self.fork(answers(listing(row(leaf(5), leaf(9))), inspection()), environ=environ)
                self.assertEqual(outcome.status, 1)
                self.assertEqual(outcome.stderr, expected)
                self.assertEqual(outcome.runs, [])

    def test_pane_that_was_not_forked_is_rejected(self):
        outcome = self.fork(answers(listing(leaf(9)), inspection()))
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: pane 9 is not the right half of a split; run tern-omp-fork from a forked pane\n",
        )
        self.assertEqual(outcome.events, [])

    def test_origin_missing_from_inspect_is_reported(self):
        outcome = self.fork(answers(listing(row(leaf(5), leaf(9))), inspection()))
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: origin pane 5 is missing from the daemon's pane list\n",
        )
        self.assertEqual(outcome.events, [])

    def test_origin_without_an_omp_session_file_is_not_an_omp_session(self):
        for origin in (entry(5), entry(5, omp_session_file="")):
            with self.subTest(origin=origin):
                outcome = self.fork(answers(listing(row(leaf(5), leaf(9))), inspection(origin)))
                self.assertEqual(outcome.status, 1)
                self.assertEqual(
                    outcome.stderr,
                    "tern-omp-fork: origin pane 5 has no omp_session_file (not an omp session)\n",
                )
                self.assertEqual(outcome.events, [])

    def test_missing_session_file_is_rejected_before_entering_the_origin(self):
        outcome = self.fork(
            answers(
                listing(row(leaf(5), leaf(9))),
                inspection(entry(5, omp_session_file=self.missing, cwd="/home/me/app")),
            )
        )
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            f"tern-omp-fork: omp session file does not exist: {self.missing}\n",
        )
        self.assertEqual(outcome.events, [])

    def test_tern_failures_are_reported(self):
        def failed(command, **kwargs):
            return completed(command, returncode=2, stderr="daemon is not running\n")

        def not_on_path(command, **kwargs):
            raise FileNotFoundError(2, "No such file or directory", "tern")

        def timed_out(command, **kwargs):
            raise subprocess.TimeoutExpired(command, 30)

        def not_an_object(command, **kwargs):
            return completed(command, stdout="[]")

        cases = (
            (failed, "tern-omp-fork: `tern ls --json` exited 2: daemon is not running\n"),
            (
                not_on_path,
                "tern-omp-fork: could not run `tern ls --json`: [Errno 2] No such file or directory: 'tern'\n",
            ),
            (timed_out, "tern-omp-fork: `tern ls --json` timed out after 30s\n"),
            (
                not_an_object,
                "tern-omp-fork: `tern ls --json` printed a JSON value that is not an object\n",
            ),
        )
        for run, expected in cases:
            with self.subTest(expected=expected):
                outcome = self.fork(run)
                self.assertEqual(outcome.status, 1)
                self.assertEqual(outcome.stderr, expected)
                self.assertEqual(outcome.events, [])

    def test_invalid_tern_json_is_reported(self):
        outcome = self.fork(lambda command, **kwargs: completed(command, stdout="{"))
        self.assertEqual(outcome.status, 1)
        self.assertTrue(outcome.stderr.startswith("tern-omp-fork: `tern ls --json` printed invalid JSON: "))

    def test_chdir_failure_is_reported_and_omp_is_not_started(self):
        outcome = self.fork(
            answers(
                listing(row(leaf(5), leaf(9))),
                inspection(entry(5, omp_session_file=self.session, cwd="/home/me/app")),
            ),
            chdir_error=FileNotFoundError(2, "No such file or directory", "/home/me/app"),
        )
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: [Errno 2] No such file or directory: '/home/me/app'\n",
        )
        self.assertEqual(outcome.events, [("chdir", "/home/me/app")])

    def test_missing_omp_is_reported(self):
        outcome = self.fork(
            answers(listing(row(leaf(5), leaf(9))), inspection(entry(5, omp_session_file=self.session))),
            exec_error=FileNotFoundError(2, "No such file or directory", "omp"),
        )
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: [Errno 2] No such file or directory: 'omp'\n",
        )
        self.assertEqual(
            outcome.events,
            [("move", "9", "new-tab"), ("exec", "omp", ["omp", "--fork", self.session])],
        )

    def test_pane_moves_to_a_new_tab_after_the_origin_session_is_resolved_and_before_exec(self):
        outcome = self.fork(
            answers(
                listing(row(leaf(5), leaf(9))),
                inspection(entry(5, omp_session_file=self.session, cwd="/home/me/app")),
            )
        )
        self.assertEqual(
            [call.args[0] for call in outcome.runs],
            [
                ["tern", "ls", "--json"],
                ["tern", "inspect", "--json"],
                ["tern", "move", "9", "new-tab"],
            ],
        )
        self.assertEqual(
            outcome.events,
            [
                ("chdir", "/home/me/app"),
                ("move", "9", "new-tab"),
                ("exec", "omp", ["omp", "--fork", self.session]),
            ],
        )

    def test_failed_move_is_reported_and_omp_is_not_started(self):
        answer = answers(
            listing(row(leaf(5), leaf(9))),
            inspection(entry(5, omp_session_file=self.session)),
        )

        def run(command, **kwargs):
            if command[1] == "move":
                return completed(command, returncode=1, stderr="no such block\n")
            return answer(command, **kwargs)

        outcome = self.fork(run)
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: `tern move 9 new-tab` exited 1: no such block\n",
        )
        self.assertEqual(outcome.events, [("move", "9", "new-tab")])


class PaneSessionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.proc = root / "proc"
        self.proc.mkdir()
        (self.proc / "meminfo").touch()
        (self.proc / "14").mkdir()
        self.sessions = root / "sessions"
        (self.sessions / "chat").mkdir(parents=True)
        self.session = self.sessions / "chat.jsonl"
        self.advisor = self.sessions / "chat" / "__advisor.jsonl"
        self.other = self.sessions / "other.jsonl"
        for file in (self.session, self.advisor, self.other):
            file.touch()

    def process(self, pid, pane, command, stdin="/dev/pts/3", cwd="/home/me/app", files=()):
        directory = self.proc / str(pid)
        (directory / "fd").mkdir(parents=True)
        (directory / "environ").write_bytes(b"HOME=/home/me\0TERN_PANE=" + str(pane).encode() + b"\0")
        (directory / "cmdline").write_bytes(b"\0".join(word.encode() for word in command) + b"\0")
        os.symlink(cwd, directory / "cwd")
        os.symlink(stdin, directory / "fd" / "0")
        for number, file in enumerate(files, start=3):
            os.symlink(file, directory / "fd" / str(number))

    def fork(self, argv):
        events = []
        stderr = io.StringIO()
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.dict(os.environ, {"PATH": "/usr/bin:/bin"}, clear=True))
            stack.enter_context(mock.patch.object(tern_omp_fork, "PROC", str(self.proc)))
            tern = stack.enter_context(mock.patch("subprocess.run"))
            stack.enter_context(mock.patch("os.chdir", side_effect=recorder(events, "chdir", None)))
            stack.enter_context(mock.patch("os.execvp", side_effect=recorder(events, "exec", None)))
            stack.enter_context(contextlib.redirect_stderr(stderr))
            status = tern_omp_fork.main(argv)
        return Outcome(status, stderr.getvalue(), events, tern.call_args_list)

    def test_forks_the_chat_of_the_named_pane_without_asking_tern(self):
        self.process(10, 5, ["-zsh"])
        self.process(11, 5, ["bun", "/home/me/.bun/bin/omp"], files=[self.session, self.advisor])
        self.process(12, 5, ["bun", "/home/me/.bun/bin/omp", "-p", "hi"], stdin="pipe:[77]", files=[self.other])
        self.process(13, 51, ["omp"], cwd="/home/me/elsewhere", files=[self.other])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.stderr, "")
        self.assertEqual(
            outcome.events,
            [("chdir", "/home/me/app"), ("exec", "omp", ["omp", "--fork", str(self.session)])],
        )
        self.assertEqual(outcome.runs, [])

    def test_pane_without_processes_here_is_reported(self):
        self.process(13, 51, ["omp"], files=[self.other])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(
            outcome.stderr,
            "tern-omp-fork: no process here carries TERN_PANE=5; open the chat in a terminal started after its"
            " shell began passing TERN_PANE\n",
        )
        self.assertEqual(outcome.events, [])

    def test_pane_without_an_interactive_omp_is_reported(self):
        self.process(10, 5, ["-zsh"])
        self.process(12, 5, ["bun", "/home/me/.bun/bin/omp", "-p", "hi"], stdin="pipe:[77]", files=[self.other])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: pane 5 runs 0 interactive omp chats, expected one\n")
        self.assertEqual(outcome.events, [])

    def test_omp_without_a_saved_chat_is_reported(self):
        self.process(11, 5, ["omp"])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: omp in pane 5 has 0 session files open, expected one\n")
        self.assertEqual(outcome.events, [])

    def test_a_deleted_session_file_is_not_forked(self):
        self.process(11, 5, ["omp"], files=[str(self.session) + " (deleted)"])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: omp in pane 5 has 0 session files open, expected one\n")
        self.assertEqual(outcome.events, [])

    def test_two_unrelated_open_sessions_are_refused(self):
        self.process(11, 5, ["omp"], files=[self.session, self.other])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: omp in pane 5 has 2 session files open, expected one\n")
        self.assertEqual(outcome.events, [])

    def test_a_command_that_only_mentions_omp_is_not_a_chat(self):
        self.process(11, 5, ["zsh", "-c", "echo", "omp"], files=[self.session])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: pane 5 runs 0 interactive omp chats, expected one\n")
        self.assertEqual(outcome.events, [])

    def test_arguments_must_be_one_pane_id(self):
        cases = (
            (["five"], "tern-omp-fork: not a pane id: 'five'\n"),
            (["5", "6"], "tern-omp-fork: usage: tern-omp-fork [PANE]\n"),
        )
        for argv, message in cases:
            with self.subTest(argv=argv):
                outcome = self.fork(argv)
                self.assertEqual(outcome.status, 1)
                self.assertEqual(outcome.stderr, message)
                self.assertEqual(outcome.events, [])


if __name__ == "__main__":
    unittest.main()
