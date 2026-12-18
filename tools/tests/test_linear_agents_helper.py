import base64
import contextlib
import fcntl
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest import mock

LINEAR_AGENTS = Path(__file__).resolve().parents[1] / ".local" / "share" / "linear-agents"
sys.path.insert(0, str(LINEAR_AGENTS))

from linear_agents import helper

EXAMPLE_CONFIG = LINEAR_AGENTS / "projects.json"
UUID = "3f2b1c4e-5d6a-4b7c-8d9e-0f1a2b3c4d5e"
RULES = "/opt/linear-agents/ticket-rules.md"
RUNNING = {"sessions": [{"name": "AG-12", "tabs": [{"blocks": [{"id": 4294967299}]}]}]}

FAKE_TERN = textwrap.dedent(
    r'''
    #!/usr/bin/env python3
    import json, os, sys
    with open(os.environ["FAKE_STATE"], "a", encoding="utf-8") as state:
        state.write(json.dumps(["tern", *sys.argv[1:]]) + "\n")
    if sys.argv[1:3] == ["ls", "--json"]:
        print(os.environ["FAKE_TERN_LS"])
    if sys.argv[1:3] == ["new", "session"]:
        print("4294967299")
    if sys.argv[3:] == ["keys", "Enter"]:
        with open(os.environ["FAKE_STATE"], encoding="utf-8") as state:
            presses = sum(json.loads(line)[3:] == ["keys", "Enter"] for line in state)
        if str(presses) == os.environ.get("FAKE_TAKES_ON_ENTER"):
            with open(os.environ["FAKE_SESSION"], "a", encoding="utf-8") as session:
                session.write("{}\n")
    '''
).lstrip()

FAKE_SANDBOX = textwrap.dedent(
    r'''
    #!/usr/bin/env python3
    import json, os, sys
    with open(os.environ["FAKE_SANDBOX_STATE"], "a", encoding="utf-8") as state:
        state.write(json.dumps(sys.argv[1:]) + "\n")
    os.execv(sys.argv[2], sys.argv[2:])
    '''
).lstrip()

FAKE_GIT = textwrap.dedent(
    r'''
    #!/usr/bin/env python3
    import json, os, sys
    with open(os.environ["FAKE_STATE"], "a", encoding="utf-8") as state:
        state.write(json.dumps(["git", *sys.argv[1:]]) + "\n")
    args = sys.argv[1:]
    while args[0] in ("-c", "-C"):
        args = args[2:]
    if args[0] == "clone":
        os.makedirs(args[2])
    elif args[:2] == ["worktree", "add"]:
        os.makedirs(args[4] if args[2] == "-b" else args[2])
    elif args[0] == "for-each-ref":
        print(os.environ["FAKE_BRANCHES"])
    elif args[0] == "rev-parse":
        sys.exit(1)
    '''
).lstrip()


class HelperTest(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.home = base / "home"
        self.home.mkdir()
        self.runtime = base / "runtime"
        self.runtime.mkdir()
        self.state = base / "state.jsonl"
        self.sandbox_state = base / "sandbox.jsonl"
        bin_dir = base / "bin"
        bin_dir.mkdir()
        self.bin_dir = bin_dir
        for name, source in (("tern", FAKE_TERN), ("git", FAKE_GIT), ("agent-sandbox", FAKE_SANDBOX)):
            script = bin_dir / name
            script.write_text(source, encoding="utf-8")
            script.chmod(0o755)
        patches = (
            mock.patch.dict(
                os.environ,
                {
                    "HOME": str(self.home),
                    "XDG_RUNTIME_DIR": str(self.runtime),
                    "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
                    "FAKE_STATE": str(self.state),
                    "FAKE_TERN_LS": json.dumps({"sessions": []}),
                    "FAKE_BRANCHES": "ag-12-fix-title",
                    "FAKE_SANDBOX_STATE": str(self.sandbox_state),
                },
            ),
            mock.patch.object(helper, "CONFIG_PATH", EXAMPLE_CONFIG),
            mock.patch.object(helper, "SANDBOX", str(bin_dir / "agent-sandbox")),
            mock.patch.object(helper, "GIT", str(bin_dir / "git")),
            mock.patch.object(helper.tern, "TERN", str(bin_dir / "tern")),
        )
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def _main(self, *args: str) -> tuple[int, str]:
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = helper.main(list(args))
        return code, out.getvalue()

    def _calls(self) -> list[list[str]]:
        if not self.state.exists():
            return []
        return [json.loads(line) for line in self.state.read_text(encoding="utf-8").splitlines()]

    def _session(self) -> Path:
        path = self.home / ".omp" / "agent" / "sessions" / "x" / f"{UUID}.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        return path

    def _fake_clock(self) -> None:
        clock = [0.0]

        def sleep(seconds: float) -> None:
            clock[0] += seconds

        self.enterContext(mock.patch.object(helper.time, "monotonic", side_effect=lambda: clock[0]))
        self.enterContext(mock.patch.object(helper.time, "sleep", side_effect=sleep))

    def _watch_op(self, offset: int) -> str:
        return json.dumps({"op": "watch", "ticket": "AG-12", "uuid": UUID, "offset": offset})

    def _records(self, out: io.StringIO) -> list[dict[str, object]]:
        return [json.loads(line) for line in out.getvalue().splitlines()]

    def _watched_records(self) -> list[dict[str, object]]:
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(0), watches)
        out = io.StringIO()
        helper._poll(watches, out)
        return self._records(out)

    def _assert_no_session_found(self) -> None:
        self.assertEqual(self._watched_records(), [])
        self.assertEqual(self._main("prepare", "AG-12", "Dotfiles", "fix")[0], 0)
        self.assertEqual(self._main("restore", "AG-12", "Dotfiles", UUID, "1G")[0], 3)
        self.assertEqual(self._new_session_calls(), [])

    def _new_session_calls(self) -> list[list[str]]:
        return [call for call in self._calls() if call[:3] == ["tern", "new", "session"]]

    def _sandbox_calls(self) -> list[list[str]]:
        if not self.sandbox_state.exists():
            return []
        return [json.loads(line) for line in self.sandbox_state.read_text(encoding="utf-8").splitlines()]

    def test_rejects_invalid_arguments_before_any_side_effect(self) -> None:
        cases = (
            ["prepare", "ag-12", "Dotfiles", "fix"],
            ["prepare", "AG-1234567", "Dotfiles", "fix"],
            ["prepare", "AG-12", "Nope", "fix"],
            ["prepare", "AG-12", "Dotfiles", "Bad Slug"],
            ["start", "AG-12", "Nope", UUID, "1G"],
            ["start", "AG-12", "Dotfiles", "NOT-A-UUID", "1G"],
            ["start", "AG-12", "Dotfiles", UUID, "1X"],
            ["restore", "AG-12", "Nope", UUID, "1G"],
            ["restore", "AG-12", "Dotfiles", "NOT-A-UUID", "1G"],
            ["send", "AG-1234567", "block-1", UUID],
            ["send", "AG-12", "4294967299", "NOT-A-UUID"],
            ["stop", "AG-12", "bad block!"],
            ["outputs", "AG-12", "-1"],
            ["cleanup", "ag-12", "Dotfiles"],
            ["cleanup", "AG-1234567", "Dotfiles"],
        )
        with mock.patch.object(sys, "stdin", io.StringIO("hi")):
            for args in cases:
                with self.subTest(args=args):
                    code, _ = self._main(*args)
                    self.assertEqual(code, 2)
        self.assertEqual(self._calls(), [])

    def test_prepare_clones_each_repo_once_and_reuses_worktrees(self) -> None:
        code, out = self._main("prepare", "AG-12", "BetterBili", "fix-title")
        self.assertEqual(code, 0)
        root = self.home / "linear-agents" / "worktrees" / "AG-12"
        self.assertEqual(
            json.loads(out),
            {
                "root": str(root),
                "repos": {"frontend": str(root / "frontend"), "backend": str(root / "backend")},
                "branches": {"frontend": "ag-12-fix-title", "backend": "ag-12-fix-title"},
            },
        )
        self.assertEqual(self._main("prepare", "AG-12", "BetterBili", "fix-title")[0], 0)
        clones = [call for call in self._calls() if "clone" in call]
        worktrees = [call for call in self._calls() if "worktree" in call]
        self.assertEqual(len(clones), 2)
        self.assertEqual(len(worktrees), 2)
        self.assertEqual(worktrees[0][-1], "origin/HEAD")

    def test_prepare_creates_nothing_under_the_agent_root_from_the_host(self) -> None:
        agent_root = self.home / "linear-agents"
        real_mkdir = Path.mkdir
        real_write_text = Path.write_text

        def guarded_mkdir(path: Path, *args: object, **kwargs: object) -> None:
            if path.is_relative_to(agent_root):
                raise AssertionError(f"host-side mkdir under the agent root: {path}")
            real_mkdir(path, *args, **kwargs)

        def guarded_write_text(path: Path, *args: object, **kwargs: object) -> int:
            if path.is_relative_to(agent_root):
                raise AssertionError(f"host-side write under the agent root: {path}")
            return real_write_text(path, *args, **kwargs)

        with (
            mock.patch.object(Path, "mkdir", guarded_mkdir),
            mock.patch.object(Path, "write_text", guarded_write_text),
        ):
            self.assertEqual(self._main("prepare", "AG-12", "Dotfiles", "fix")[0], 0)
        self.assertEqual(
            self._sandbox_calls()[0],
            ["Dotfiles", "/usr/bin/mkdir", "-p", str(agent_root / "worktrees" / "AG-12"), str(agent_root / "repos")],
        )
        self.assertEqual(sorted(path.name for path in (agent_root / "worktrees").iterdir()), ["AG-12"])

    def test_start_opens_the_sandboxed_omp_block(self) -> None:
        self.assertEqual(self._main("prepare", "AG-12", "Dotfiles", "fix")[0], 0)
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(RUNNING)}), mock.patch.object(
            helper.time, "time", return_value=1700000000.0
        ):
            code, out = self._main("start", "AG-12", "Dotfiles", UUID, "1G")
        self.assertEqual((code, out), (0, "4294967299\n"))
        root = self.home / "linear-agents" / "worktrees" / "AG-12"
        self.assertEqual(
            self._new_session_calls()[-1],
            [
                "tern",
                "new",
                "session",
                "AG-12",
                "--cwd",
                str(root),
                "--",
                "systemd-run",
                "--user",
                "--scope",
                "--collect",
                "--quiet",
                "-p",
                "MemoryMax=1G",
                "--unit",
                "linear-ag-12-3f2b1c4e-1700000000",
                str(self.bin_dir / "agent-sandbox"),
                "Dotfiles",
                "omp",
                "--session-id",
                UUID,
                "--append-system-prompt",
                RULES,
                "@/var/lib/linear-agents-in/AG-12/prompt.md",
            ],
        )

    def test_restore_exits_3_without_a_session_file(self) -> None:
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        self.assertEqual(self._main("restore", "AG-12", "Dotfiles", UUID, "1G")[0], 3)
        self.assertFalse(any(call[:2] == ["tern", "new"] for call in self._calls()))

    def test_restore_reopens_the_session_file_found_by_uuid(self) -> None:
        session = self._session()
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(RUNNING)}):
            self.assertEqual(self._main("restore", "AG-12", "Dotfiles", UUID, "1G")[0], 0)
        argv = self._new_session_calls()[-1]
        index = argv.index("--restore")
        self.assertEqual(argv[index : index + 2], ["--restore", str(session)])

    def test_send_pastes_the_message_then_presses_enter(self) -> None:
        session = self._session()
        self._fake_clock()
        with (
            mock.patch.dict(
                os.environ,
                {
                    "FAKE_TERN_LS": json.dumps(RUNNING),
                    "FAKE_SESSION": str(session),
                    "FAKE_TAKES_ON_ENTER": "1",
                },
            ),
            mock.patch.object(sys, "stdin", io.StringIO("hello\n- bullet")),
        ):
            code, out = self._main("send", "AG-12", "4294967299", UUID)
        self.assertEqual((code, out), (0, ""))
        self.assertEqual(
            self._calls(),
            [
                ["tern", "ls", "--json"],
                ["tern", "send", "4294967299", "paste", "--", "hello\n- bullet"],
                ["tern", "send", "4294967299", "keys", "Enter"],
            ],
        )

    def test_send_presses_enter_again_until_omp_takes_the_reply(self) -> None:
        session = self._session()
        self._fake_clock()
        with (
            mock.patch.dict(
                os.environ,
                {
                    "FAKE_TERN_LS": json.dumps(RUNNING),
                    "FAKE_SESSION": str(session),
                    "FAKE_TAKES_ON_ENTER": "2",
                },
            ),
            mock.patch.object(sys, "stdin", io.StringIO("hello")),
        ):
            code, out = self._main("send", "AG-12", "4294967299", UUID)
        self.assertEqual((code, out), (0, ""))
        self.assertEqual(
            self._calls(),
            [
                ["tern", "ls", "--json"],
                ["tern", "send", "4294967299", "paste", "--", "hello"],
                ["tern", "send", "4294967299", "keys", "Enter"],
                ["tern", "send", "4294967299", "keys", "Enter"],
            ],
        )

    def test_send_fails_when_omp_never_takes_the_reply(self) -> None:
        self._session()
        self._fake_clock()
        err = io.StringIO()
        with (
            mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(RUNNING)}),
            mock.patch.object(sys, "stdin", io.StringIO("hello")),
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(err),
        ):
            code = helper.main(["send", "AG-12", "4294967299", UUID])
        self.assertEqual(code, 6)
        self.assertEqual(err.getvalue(), "linear-agent-helper: omp did not take the reply for AG-12\n")
        self.assertEqual(
            self._calls(),
            [
                ["tern", "ls", "--json"],
                ["tern", "send", "4294967299", "paste", "--", "hello"],
                ["tern", "send", "4294967299", "keys", "Enter"],
                ["tern", "send", "4294967299", "keys", "Enter"],
                ["tern", "send", "4294967299", "keys", "Enter"],
            ],
        )

    def test_stop_presses_escape(self) -> None:
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(RUNNING)}):
            self.assertEqual(self._main("stop", "AG-12", "4294967299"), (0, ""))
        self.assertEqual(self._calls(), [["tern", "ls", "--json"], ["tern", "send", "4294967299", "keys", "Escape"]])

    def test_send_and_stop_refuse_a_block_listed_under_another_session(self) -> None:
        listing = {"sessions": [{"name": "AG-13", "tabs": [{"blocks": [{"id": 4294967309}]}]}]}
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(listing)}), mock.patch.object(
            sys, "stdin", io.StringIO("hello")
        ):
            for args in (["send", "AG-12", "4294967309", UUID], ["stop", "AG-12", "4294967309"]):
                with self.subTest(args=args):
                    err = io.StringIO()
                    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
                        code = helper.main(args)
                    self.assertEqual(code, 5)
                    self.assertEqual(err.getvalue(), "linear-agent-helper: block 4294967309 does not belong to AG-12\n")
        self.assertEqual(self._calls(), [["tern", "ls", "--json"], ["tern", "ls", "--json"]])

    def test_watch_emits_each_complete_line_once_with_its_offset(self) -> None:
        session = self._session()
        helper_config = helper._load()
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper_config, self._watch_op(0), watches)
        out = io.StringIO()
        with session.open("ab") as handle:
            handle.write(b"one\ntwo\nthr")
        helper._poll(watches, out)
        with session.open("ab") as handle:
            handle.write(b"ee\n")
        helper._poll(watches, out)
        helper._poll(watches, out)
        self.assertEqual(
            self._records(out),
            [
                {"ticket": "AG-12", "offset": 4, "line": "one"},
                {"ticket": "AG-12", "offset": 8, "line": "two"},
                {"ticket": "AG-12", "offset": 14, "line": "three"},
            ],
        )

    def test_watch_resumes_from_the_given_offset(self) -> None:
        session = self._session()
        session.write_bytes(b"one\ntwo\n")
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(4), watches)
        out = io.StringIO()
        helper._poll(watches, out)
        self.assertEqual(self._records(out), [{"ticket": "AG-12", "offset": 8, "line": "two"}])

    def test_watch_skips_and_reports_a_line_over_1_mib(self) -> None:
        session = self._session()
        session.write_bytes(b"x" * (1024 * 1024 + 10) + b"\nok\n")
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(0), watches)
        out = io.StringIO()
        helper._poll(watches, out)
        self.assertEqual(
            self._records(out),
            [
                {"ticket": "AG-12", "offset": 1048587, "skipped": 1048586},
                {"ticket": "AG-12", "offset": 1048590, "line": "ok"},
            ],
        )

    def test_unwatch_stops_emission(self) -> None:
        session = self._session()
        watches: dict[str, helper._Watch] = {}
        config = helper._load()
        helper._apply_op(config, self._watch_op(0), watches)
        out = io.StringIO()
        with session.open("ab") as handle:
            handle.write(b"one\n")
        helper._poll(watches, out)
        helper._apply_op(config, json.dumps({"op": "unwatch", "ticket": "AG-12"}), watches)
        with session.open("ab") as handle:
            handle.write(b"two\n")
        helper._poll(watches, out)
        self.assertEqual(self._records(out), [{"ticket": "AG-12", "offset": 4, "line": "one"}])

    def test_watch_streams_lines_and_exits_on_stdin_eof(self) -> None:
        session = self._session()
        session.write_bytes(b"one\ntwo\n")
        out = io.StringIO()
        helper._watch(helper._load(), io.StringIO(self._watch_op(0) + "\n"), out)
        self.assertEqual(
            self._records(out),
            [
                {"ticket": "AG-12", "offset": 4, "line": "one"},
                {"ticket": "AG-12", "offset": 8, "line": "two"},
            ],
        )

    def test_cleanup_closes_ticket_blocks_and_removes_worktrees_and_branches(self) -> None:
        self._main("prepare", "AG-12", "BetterBili", "fix-title")
        root = self.home / "linear-agents" / "worktrees" / "AG-12"
        repos = self.home / "linear-agents" / "repos"
        listing = {
            "sessions": [
                {"name": "AG-12", "tabs": []},
                {"name": "AG-13", "tabs": [{"blocks": [{"id": 4294967309}]}]},
            ]
        }
        before = len(self._calls())
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(listing)}):
            self.assertEqual(self._main("cleanup", "AG-12", "BetterBili"), (0, ""))
        expected: list[list[str]] = [
            ["tern", "ls", "--json"],
            ["tern", "kill", "session", "AG-12"],
        ]
        for clone, key in ((repos / "betterbili-landing-studio", "frontend"), (repos / "zhongwen-video", "backend")):
            expected += [
                ["git", "-C", str(clone), "worktree", "prune"],
                ["git", "-C", str(clone), "worktree", "remove", "--force", str(root / key)],
                ["git", "-C", str(clone), "for-each-ref", "--format=%(refname:short)", "refs/heads/ag-12-*"],
                ["git", "-C", str(clone), "branch", "-D", "ag-12-fix-title"],
            ]
        self.assertEqual(self._calls()[before:], expected)
        self.assertFalse(root.exists())
        before = len(self._calls())
        with mock.patch.dict(os.environ, {"FAKE_BRANCHES": ""}):
            self.assertEqual(self._main("cleanup", "AG-12", "BetterBili"), (0, ""))
        expected_again: list[list[str]] = [["tern", "ls", "--json"]]
        for clone in (repos / "betterbili-landing-studio", repos / "zhongwen-video"):
            expected_again += [
                ["git", "-C", str(clone), "worktree", "prune"],
                ["git", "-C", str(clone), "for-each-ref", "--format=%(refname:short)", "refs/heads/ag-12-*"],
            ]
        self.assertEqual(self._calls()[before:], expected_again)

    def test_cleanup_removes_a_planted_symlink_without_touching_its_target(self) -> None:
        outside = self.home / "outside"
        outside.mkdir()
        (outside / "keep.txt").write_text("keep", encoding="utf-8")
        worktrees = self.home / "linear-agents" / "worktrees"
        worktrees.mkdir(parents=True)
        root = worktrees / "AG-12"
        root.symlink_to(outside, target_is_directory=True)
        with (
            mock.patch.object(shutil, "rmtree", side_effect=AssertionError("host-side rmtree")),
            mock.patch.object(os, "unlink", side_effect=AssertionError("host-side unlink")),
            mock.patch.object(os, "rmdir", side_effect=AssertionError("host-side rmdir")),
        ):
            self.assertEqual(self._main("cleanup", "AG-12", "Dotfiles"), (0, ""))
        self.assertEqual(self._sandbox_calls(), [["Dotfiles", "/usr/bin/rm", "-rf", "--", str(root)]])
        self.assertFalse(root.is_symlink())
        self.assertEqual((outside / "keep.txt").read_text(encoding="utf-8"), "keep")

    def test_cleanup_rejects_an_unknown_project_before_running_anything(self) -> None:
        root = self.home / "linear-agents" / "worktrees" / "AG-12"
        root.mkdir(parents=True)
        (root / "keep.txt").write_text("keep", encoding="utf-8")
        self.assertEqual(self._main("cleanup", "AG-12", "Nope")[0], 2)
        self.assertEqual(self._calls(), [])
        self.assertEqual(self._sandbox_calls(), [])
        self.assertEqual((root / "keep.txt").read_text(encoding="utf-8"), "keep")

    def test_start_kills_an_existing_session_of_the_same_name_first(self) -> None:
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        listing = RUNNING
        before = len(self._calls())
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(listing)}):
            self.assertEqual(self._main("start", "AG-12", "Dotfiles", UUID, "1G"), (0, "4294967299\n"))
        calls = self._calls()[before:]
        self.assertEqual(calls[:2], [["tern", "ls", "--json"], ["tern", "kill", "session", "AG-12"]])
        self.assertEqual(len(calls), 4)
        self.assertEqual(calls[2][:3], ["tern", "new", "session"])
        self.assertEqual(calls[3], ["tern", "ls", "--json"])

    def test_restore_kills_an_existing_session_of_the_same_name_first(self) -> None:
        self._session()
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        listing = RUNNING
        before = len(self._calls())
        with mock.patch.dict(os.environ, {"FAKE_TERN_LS": json.dumps(listing)}):
            self.assertEqual(self._main("restore", "AG-12", "Dotfiles", UUID, "1G")[0], 0)
        calls = self._calls()[before:]
        self.assertEqual(calls[:2], [["tern", "ls", "--json"], ["tern", "kill", "session", "AG-12"]])
        self.assertEqual(len(calls), 4)
        self.assertEqual(calls[2][:3], ["tern", "new", "session"])
        self.assertEqual(calls[3], ["tern", "ls", "--json"])

    def test_outputs_lists_fresh_small_pngs_only(self) -> None:
        out_dir = self.home / "linear-agents" / "worktrees" / "AG-12" / ".linear" / "out"
        out_dir.mkdir(parents=True)
        (out_dir / "plan.png").write_bytes(b"fake-png")
        (out_dir / "old.png").write_bytes(b"old")
        os.utime(out_dir / "old.png", ns=(1000, 1000))
        (out_dir / "huge.png").write_bytes(b"0" * (10 * 1024 * 1024 + 1))
        (out_dir / "notes.txt").write_bytes(b"text")
        (out_dir / "link.png").symlink_to(out_dir / "plan.png")
        code, out = self._main("outputs", "AG-12", "2000")
        self.assertEqual(code, 0)
        self.assertEqual(
            json.loads(out),
            [
                {
                    "name": "plan.png",
                    "mtime_ns": (out_dir / "plan.png").stat().st_mtime_ns,
                    "base64": base64.b64encode(b"fake-png").decode("ascii"),
                }
            ],
        )

    def test_git_and_mkdir_run_through_the_sandbox_with_the_project(self) -> None:
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        calls = self._sandbox_calls()
        self.assertEqual(calls[0][:2], ["Dotfiles", "/usr/bin/mkdir"])
        self.assertGreater(len(calls), 1)
        for argv in calls[1:]:
            self.assertEqual(argv[:2], ["Dotfiles", str(self.bin_dir / "git")])

    def test_start_exits_4_when_the_new_block_is_not_listed(self) -> None:
        self._main("prepare", "AG-12", "Dotfiles", "fix")
        with mock.patch.object(helper, "BLOCK_LISTED_TIMEOUT_S", 0):
            self.assertEqual(self._main("start", "AG-12", "Dotfiles", UUID, "1G")[0], 4)

    def test_kill_failure_is_tolerated_only_when_no_blocks_remain(self) -> None:
        with mock.patch.object(helper.tern, "session_exists", return_value=True), mock.patch.object(
            helper.tern, "kill_session", side_effect=helper.tern.TernError("kill failed")
        ):
            with (
                mock.patch.object(helper.tern, "session_blocks", return_value=[]),
                self.assertLogs(helper.LOG, "WARNING"),
            ):
                helper._kill_ticket_session("AG-12")
            with (
                mock.patch.object(helper.tern, "session_blocks", return_value=["4294967299"]),
                self.assertRaises(helper.tern.TernError),
            ):
                helper._kill_ticket_session("AG-12")

    def test_repo_lock_lives_under_the_runtime_dir_and_excludes_a_second_holder(self) -> None:
        lock_dir = self.runtime / "linear-agents"
        with helper._repo_lock("betterbili-landing-studio"):
            self.assertEqual([path.name for path in lock_dir.iterdir()], ["betterbili-landing-studio.lock"])
            self.assertEqual(lock_dir.stat().st_mode & 0o777, 0o700)
            descriptor = os.open(lock_dir / "betterbili-landing-studio.lock", os.O_RDWR)
            try:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            finally:
                os.close(descriptor)
        self.assertFalse((self.home / "linear-agents").exists())

    def test_outputs_stops_at_the_file_and_byte_caps(self) -> None:
        out_dir = self.home / "linear-agents" / "worktrees" / "AG-12" / ".linear" / "out"
        out_dir.mkdir(parents=True)
        for index, name in enumerate(("a.png", "b.png", "c.png")):
            path = out_dir / name
            path.write_bytes(b"12345")
            os.utime(path, ns=(1000 + index, 1000 + index))
        with mock.patch.object(helper, "MAX_OUTPUTS_BYTES", 12):
            _, out = self._main("outputs", "AG-12", "500")
        self.assertEqual([item["name"] for item in json.loads(out)], ["a.png", "b.png"])
        with mock.patch.object(helper, "MAX_OUTPUT_FILES", 1):
            _, out = self._main("outputs", "AG-12", "500")
        self.assertEqual([item["name"] for item in json.loads(out)], ["a.png"])

    def test_watch_does_not_follow_a_symlinked_session_file(self) -> None:
        target = self.home / "outside.jsonl"
        target.write_bytes(b"secret\n")
        session = self._session()
        session.unlink()
        session.symlink_to(target)
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(0), watches)
        out = io.StringIO()
        helper._poll(watches, out)
        self.assertEqual(self._records(out), [])

    def test_outputs_ignores_a_symlink_on_the_out_directory_path(self) -> None:
        outside = self.home.parent / "outside"
        (outside / "out").mkdir(parents=True)
        (outside / "out" / "plan.png").write_bytes(b"fake-png")
        ticket_root = self.home / "linear-agents" / "worktrees" / "AG-12"
        ticket_root.mkdir(parents=True)
        (ticket_root / ".linear").symlink_to(outside, target_is_directory=True)
        self.assertEqual(self._main("outputs", "AG-12", "0"), (0, "[]\n"))

    def test_watch_and_restore_ignore_a_sessions_directory_symlinked_outside_home(self) -> None:
        outside = self.home.parent / "outside"
        (outside / "x").mkdir(parents=True)
        (outside / "x" / f"{UUID}.jsonl").write_bytes(b"secret\n")
        sessions = self.home / ".omp" / "agent" / "sessions"
        sessions.parent.mkdir(parents=True)
        sessions.symlink_to(outside, target_is_directory=True)
        self._assert_no_session_found()

    def test_watch_and_restore_ignore_an_agent_directory_symlinked_outside_home(self) -> None:
        outside = self.home.parent / "outside"
        (outside / "sessions" / "x").mkdir(parents=True)
        (outside / "sessions" / "x" / f"{UUID}.jsonl").write_bytes(b"secret\n")
        omp = self.home / ".omp"
        omp.mkdir()
        (omp / "agent").symlink_to(outside, target_is_directory=True)
        self._assert_no_session_found()

    def test_watch_rechecks_a_cached_session_path_through_its_directories(self) -> None:
        self._session().write_bytes(b"one\n")
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(0), watches)
        out = io.StringIO()
        helper._poll(watches, out)
        sessions = self.home / ".omp" / "agent" / "sessions"
        moved = self.home.parent / "moved"
        sessions.rename(moved)
        sessions.symlink_to(moved, target_is_directory=True)
        (moved / "x" / f"{UUID}.jsonl").write_bytes(b"one\nleaked\n")
        helper._poll(watches, out)
        self.assertEqual(self._records(out), [{"ticket": "AG-12", "offset": 4, "line": "one"}])

    def test_session_search_stops_at_the_entry_bound(self) -> None:
        self._session().write_bytes(b"one\n")
        sessions = self.home / ".omp" / "agent" / "sessions"
        for index in range(5):
            (sessions / f"decoy-{index}.txt").touch()
        with mock.patch.object(helper, "SESSION_SEARCH_ENTRIES", 6):
            self.assertEqual(self._watched_records(), [])
        with mock.patch.object(helper, "SESSION_SEARCH_ENTRIES", 7):
            self.assertEqual(self._watched_records(), [{"ticket": "AG-12", "offset": 4, "line": "one"}])

    def test_session_search_does_not_descend_past_its_depth_bound(self) -> None:
        sessions = self.home / ".omp" / "agent" / "sessions"
        too_deep = sessions / "a" / "b" / "c" / "d"
        too_deep.mkdir(parents=True)
        (too_deep / f"{UUID}.jsonl").write_bytes(b"one\n")
        self.assertEqual(self._watched_records(), [])
        shutil.rmtree(sessions)
        within = sessions / "a" / "b" / "c"
        within.mkdir(parents=True)
        (within / f"{UUID}.jsonl").write_bytes(b"one\n")
        self.assertEqual(self._watched_records(), [{"ticket": "AG-12", "offset": 4, "line": "one"}])

    def test_watch_does_not_search_again_within_five_seconds_of_a_miss(self) -> None:
        clock = [100.0]
        watches: dict[str, helper._Watch] = {}
        helper._apply_op(helper._load(), self._watch_op(0), watches)
        out = io.StringIO()
        with mock.patch.object(helper.time, "monotonic", side_effect=lambda: clock[0]):
            helper._poll(watches, out)
            self._session().write_bytes(b"one\n")
            clock[0] = 104.9
            helper._poll(watches, out)
            self.assertEqual(self._records(out), [])
            clock[0] = 105.0
            helper._poll(watches, out)
        self.assertEqual(self._records(out), [{"ticket": "AG-12", "offset": 4, "line": "one"}])

    def test_watch_skips_an_unreadable_session_subdirectory(self) -> None:
        self._session().write_bytes(b"one\n")
        locked = self.home / ".omp" / "agent" / "sessions" / "locked"
        locked.mkdir()
        locked.chmod(0)
        self.addCleanup(locked.chmod, 0o755)
        self.assertEqual(self._watched_records(), [{"ticket": "AG-12", "offset": 4, "line": "one"}])


class TernDaemonWaitTest(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.socket = Path(temp.name) / "tern.sock"
        self.enterContext(mock.patch.dict(os.environ, {"TERN_DAEMON_SOCKET": str(self.socket)}))

    def test_runs_the_command_once_the_daemon_socket_reappears(self) -> None:
        events: list[str] = []

        def sleep(seconds: float) -> None:
            events.append("sleep")
            if events.count("sleep") == 2:
                self.socket.touch()

        def run(argv: list[str], **kwargs: object) -> subprocess.CompletedProcess[str]:
            events.append("run")
            return subprocess.CompletedProcess(argv, 0, stdout="{}", stderr="")

        with (
            mock.patch.object(helper.time, "monotonic", return_value=0.0),
            mock.patch.object(helper.time, "sleep", side_effect=sleep),
            mock.patch.object(helper.tern.subprocess, "run", side_effect=run),
        ):
            self.assertEqual(helper.tern.ls(), {})
        self.assertEqual(events, ["sleep", "sleep", "run"])

    def test_fails_without_running_the_command_when_the_daemon_socket_never_appears(self) -> None:
        clock = [0.0]

        def sleep(seconds: float) -> None:
            clock[0] += seconds

        with (
            mock.patch.object(helper.time, "monotonic", side_effect=lambda: clock[0]),
            mock.patch.object(helper.time, "sleep", side_effect=sleep),
            mock.patch.object(helper.tern.subprocess, "run") as run,
            self.assertRaises(helper.tern.TernError) as caught,
        ):
            helper.tern.ls()
        run.assert_not_called()
        self.assertEqual(str(caught.exception), f"tern daemon socket {self.socket} did not appear")


if __name__ == "__main__":
    unittest.main()
