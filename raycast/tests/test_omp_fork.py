import importlib.util
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.path.join(os.path.dirname(HERE), "scripts", "omp-fork.py")
spec = importlib.util.spec_from_file_location("omp_fork", SCRIPT)
omp_fork = importlib.util.module_from_spec(spec)
spec.loader.exec_module(omp_fork)


def block(block_id, focused=False):
    return {"id": block_id, "program": "/bin/zsh", "focused": focused, "live": True}


def tab(tab_id, blocks, shown=True):
    return {"id": tab_id, "number": 1, "shown": shown, "blocks": blocks, "splits": {"Leaf": blocks[0]["id"]}}


def session(session_id, tabs, shown=True):
    return {"id": session_id, "name": "Default", "shown": shown, "tabs": tabs}


def pane_entry(pane_id, omp_session_file="/tmp/session.jsonl"):
    entry = {"pane": pane_id, "program": "omp", "cwd": "/tmp"}
    if omp_session_file is not None:
        entry["omp_session_file"] = omp_session_file
    return entry


def client(kind, window="", conn=1):
    return {"conn": conn, "window": window, "kind": kind, "since": 0}


def snapshot(sessions=(), panes=(), clients=()):
    return {"sessions": list(sessions), "detached": [], "panes": list(panes), "clients": list(clients)}


def happy_snapshot(pane_id=101):
    sessions = [
        session(
            1,
            [
                tab(11, [block(pane_id, focused=True)], shown=True),
                tab(12, [block(202, focused=True)], shown=False),
            ],
            shown=True,
        ),
        session(2, [tab(21, [block(303, focused=True)], shown=True)], shown=False),
    ]
    return snapshot(sessions, [pane_entry(pane_id), pane_entry(202), pane_entry(303)], [client("window")])


class FocusedPaneTests(unittest.TestCase):
    def test_returns_shown_tab_block_ignoring_hidden_tabs_and_sessions(self):
        self.assertEqual(omp_fork.focused_chat(happy_snapshot()), (101, "/tmp/session.jsonl", "/tmp"))

    def test_hidden_tab_focused_block_never_wins(self):
        sessions = [session(1, [tab(11, [block(202, focused=True)], shown=False)], shown=True)]
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(snapshot(sessions, [pane_entry(202)], [client("window")]))
        self.assertIn("found 0", str(raised.exception))

    def test_hidden_session_focused_block_never_wins(self):
        sessions = [
            session(1, [tab(11, [block(202)], shown=True)], shown=True),
            session(2, [tab(21, [block(303, focused=True)], shown=True)], shown=False),
        ]
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(snapshot(sessions, [pane_entry(202), pane_entry(303)], [client("window")]))
        self.assertIn("found 0", str(raised.exception))

    def test_two_shown_sessions_are_ambiguous(self):
        sessions = [
            session(1, [tab(11, [block(101, focused=True)], shown=True)], shown=True),
            session(2, [tab(21, [block(303, focused=True)], shown=True)], shown=True),
        ]
        state = snapshot(sessions, [pane_entry(101), pane_entry(303)], [client("window")])
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(state)
        self.assertIn("found 2", str(raised.exception))

    def test_two_focused_blocks_in_one_shown_tab_are_ambiguous(self):
        sessions = [session(1, [tab(11, [block(101, focused=True), block(202, focused=True)], shown=True)])]
        state = snapshot(sessions, [pane_entry(101), pane_entry(202)], [client("window")])
        with self.assertRaises(omp_fork.ForkError):
            omp_fork.focused_chat(state)

    def test_two_windows_are_ambiguous(self):
        clients = [client("window", "w1", conn=1), client("window", "w2", conn=2)]
        state = snapshot([session(1, [tab(11, [block(101, focused=True)])])], [pane_entry(101)], clients)
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(state)
        self.assertIn("found 2", str(raised.exception))

    def test_no_window_client_fails(self):
        state = snapshot([session(1, [tab(11, [block(101, focused=True)])])], [pane_entry(101)], [])
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(state)
        self.assertIn("found 0", str(raised.exception))

    def test_cli_clients_do_not_count_as_windows(self):
        clients = [client("cli", conn=1), client("cli", conn=2)]
        state = snapshot([session(1, [tab(11, [block(101, focused=True)])])], [pane_entry(101)], clients)
        with self.assertRaises(omp_fork.ForkError):
            omp_fork.focused_chat(state)

    def test_duplicate_entries_of_one_window_count_once(self):
        clients = [client("window", "", conn=1), client("window", "", conn=2)]
        state = snapshot([session(1, [tab(11, [block(101, focused=True)])])], [pane_entry(101)], clients)
        self.assertEqual(omp_fork.focused_chat(state).pane, 101)

    def test_missing_pane_entry_fails(self):
        sessions = [session(1, [tab(11, [block(999, focused=True)], shown=True)])]
        state = snapshot(sessions, [pane_entry(101)], [client("window")])
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(state)
        self.assertIn("missing from the daemon's pane list", str(raised.exception))

    def test_pane_without_omp_session_file_fails(self):
        sessions = [session(1, [tab(11, [block(101, focused=True)], shown=True)])]
        state = snapshot(sessions, [pane_entry(101, omp_session_file=None)], [client("window")])
        with self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.focused_chat(state)
        self.assertIn("omp_session_file", str(raised.exception))

    def test_omp_session_file_fails(self):
        sessions = [session(1, [tab(11, [block(101, focused=True)], shown=True)])]
        state = snapshot(sessions, [pane_entry(101, omp_session_file="")], [client("window")])
        with self.assertRaises(omp_fork.ForkError):
            omp_fork.focused_chat(state)


class ForkTests(unittest.TestCase):
    def fork(self, state):
        commands = []

        def run(command, **kwargs):
            commands.append(command[1:])
            answers = {"inspect": state, "new": {"session": 1, "tab": 40, "block": 41}, "focus": {"block": 41}}
            return subprocess.CompletedProcess(command, 0, stdout=json.dumps(answers[command[1]]), stderr="")

        shell = mock.Mock(pw_shell="/bin/zsh")
        with mock.patch("subprocess.run", side_effect=run), mock.patch("pwd.getpwuid", return_value=shell):
            pane = omp_fork.fork_focused()
        return pane, commands

    def test_opens_and_shows_a_tab_that_forks_the_focused_chat_in_its_folder(self):
        pane, commands = self.fork(happy_snapshot())
        self.assertEqual(pane, 101)
        self.assertEqual(
            commands,
            [
                ["inspect", "--json"],
                ["new", "tab", "--json", "--cwd", "/tmp", "--"]
                + ["/bin/zsh", "-lic", 'exec omp --fork "$1"', "/bin/zsh", "/tmp/session.jsonl"],
                ["focus", "41", "--json"],
            ],
        )

    def test_a_failed_tab_is_reported(self):
        def run(command, **kwargs):
            if command[1] == "inspect":
                return subprocess.CompletedProcess(command, 0, stdout=json.dumps(happy_snapshot()), stderr="")
            return subprocess.CompletedProcess(command, 2, stdout="", stderr="no window")

        with mock.patch("subprocess.run", side_effect=run), self.assertRaises(omp_fork.ForkError) as raised:
            omp_fork.fork_focused()
        self.assertEqual(str(raised.exception), "`tern new tab --json` failed (2): no window")


if __name__ == "__main__":
    unittest.main()
