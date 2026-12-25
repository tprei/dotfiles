import contextlib
import importlib.machinery
import importlib.util
import io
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
LINK = Path(__file__).resolve().parents[1] / ".local" / "bin" / "tern-omp-fork"
LOADER = importlib.machinery.SourceFileLoader("tern_omp_fork", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("tern_omp_fork", LOADER)
tern_omp_fork = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(tern_omp_fork)

Outcome = namedtuple("Outcome", "status stderr events")


def recorder(events, kind, error):
    def record(*args):
        events.append((kind, *args))
        if error is not None:
            raise error

    return record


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

    def fork(self, argv, chdir_error=None, exec_error=None):
        events = []
        stderr = io.StringIO()
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.dict(os.environ, {"PATH": "/usr/bin:/bin"}, clear=True))
            stack.enter_context(mock.patch.object(tern_omp_fork, "PROC", str(self.proc)))
            stack.enter_context(mock.patch("os.chdir", side_effect=recorder(events, "chdir", chdir_error)))
            stack.enter_context(mock.patch("os.execvp", side_effect=recorder(events, "exec", exec_error)))
            stack.enter_context(contextlib.redirect_stderr(stderr))
            status = tern_omp_fork.main(argv)
        return Outcome(status, stderr.getvalue(), events)

    def test_forks_the_chat_of_the_named_pane(self):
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

    def test_the_link_on_path_finds_the_search_beside_the_script(self):
        result = subprocess.run(
            [sys.executable, str(LINK), "999999999999999999"], capture_output=True, text=True, check=False, timeout=30
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr,
            "tern-omp-fork: no process here carries TERN_PANE=999999999999999999; open the chat in a terminal started"
            " after its shell began passing TERN_PANE\n",
        )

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

    def test_a_session_file_that_is_gone_is_rejected_before_entering_its_directory(self):
        missing = str(self.sessions / "gone.jsonl")
        self.process(11, 5, ["omp"], files=[missing])
        outcome = self.fork(["5"])
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, f"tern-omp-fork: omp session file does not exist: {missing}\n")
        self.assertEqual(outcome.events, [])

    def test_chdir_failure_is_reported_and_omp_is_not_started(self):
        self.process(11, 5, ["omp"], files=[self.session])
        outcome = self.fork(["5"], chdir_error=FileNotFoundError(2, "No such file or directory", "/home/me/app"))
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: [Errno 2] No such file or directory: '/home/me/app'\n")
        self.assertEqual(outcome.events, [("chdir", "/home/me/app")])

    def test_missing_omp_is_reported(self):
        self.process(11, 5, ["omp"], files=[self.session])
        outcome = self.fork(["5"], exec_error=FileNotFoundError(2, "No such file or directory", "omp"))
        self.assertEqual(outcome.status, 1)
        self.assertEqual(outcome.stderr, "tern-omp-fork: [Errno 2] No such file or directory: 'omp'\n")

    def test_arguments_must_be_one_pane_id(self):
        cases = (
            (["five"], "tern-omp-fork: not a pane id: 'five'\n"),
            ([], "tern-omp-fork: usage: tern-omp-fork PANE\n"),
            (["5", "6"], "tern-omp-fork: usage: tern-omp-fork PANE\n"),
        )
        for argv, message in cases:
            with self.subTest(argv=argv):
                outcome = self.fork(argv)
                self.assertEqual(outcome.status, 1)
                self.assertEqual(outcome.stderr, message)
                self.assertEqual(outcome.events, [])


if __name__ == "__main__":
    unittest.main()
