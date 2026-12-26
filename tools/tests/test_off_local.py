import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "off"))

from offload import local

SHARE = Path(__file__).resolve().parents[1] / ".local" / "share" / "off"
OFF = """\
import sys

sys.path.insert(0, {share!r})
from offload import cli, local

local.small_machine = lambda limit_gb: {small}
sys.exit(cli.main(sys.argv[1:]))
"""


class LocalQueueTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name)
        self.off = self.home / "off.py"
        self.set_small(small=False)
        self.env = {
            "HOME": str(self.home),
            "PATH": os.environ["PATH"],
        }

    def set_small(self, *, small: bool) -> None:
        self.off.write_text(OFF.format(share=str(SHARE), small=small))

    def start(self, *args: str) -> subprocess.Popen[str]:
        process = subprocess.Popen(
            [sys.executable, str(self.off), "local", *args],
            cwd=self.home,
            env=self.env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(process.communicate)
        self.addCleanup(process.terminate)
        return process

    def wait_for_file(self, name: str) -> None:
        deadline = time.monotonic() + 20
        while not (self.home / name).exists():
            self.assertLess(time.monotonic(), deadline, f"{name} never appeared")
            time.sleep(0.05)

    def test_passes_the_command_output_and_exit_code_through(self) -> None:
        self.set_small(small=True)
        process = self.start("--", "echo one two; exit 3")
        self.assertEqual(process.communicate(timeout=30)[0], "one two\n")
        self.assertEqual(process.returncode, 3)

    def test_a_small_machine_gives_up_while_another_command_runs(self) -> None:
        self.set_small(small=True)
        self.start("--", "touch started; sleep 30")
        self.wait_for_file("started")
        second = self.start("--wait", "1s", "--", "touch second")
        _, errors = second.communicate(timeout=30)
        self.assertEqual(second.returncode, 75)
        self.assertIn("nothing ran", errors)
        self.assertFalse((self.home / "second").exists())

    def test_the_next_command_runs_once_the_first_ends(self) -> None:
        self.set_small(small=True)
        first = self.start("--", "touch started; until [ -e finish ]; do sleep 0.1; done")
        self.wait_for_file("started")
        second = self.start("--", "echo ran")
        time.sleep(1)
        self.assertIsNone(second.poll())
        (self.home / "finish").touch()
        self.assertEqual(first.wait(timeout=30), 0)
        self.assertEqual(second.communicate(timeout=30)[0], "ran\n")

    def test_other_machines_run_commands_side_by_side(self) -> None:
        self.start("--", "touch started; sleep 30")
        self.wait_for_file("started")
        second = self.start("--wait", "1s", "--", "echo ran")
        self.assertEqual(second.communicate(timeout=30)[0], "ran\n")

    def test_a_command_inside_a_queued_one_does_not_wait_for_itself(self) -> None:
        self.set_small(small=True)
        off = f"{sys.executable} {self.off}"
        process = self.start("--", f"{off} local --wait 1s -- echo nested")
        self.assertEqual(process.communicate(timeout=30)[0], "nested\n")

    def test_stopping_the_queue_stops_what_the_command_started(self) -> None:
        self.set_small(small=True)
        process = self.start("--", "sleep 60 & echo $! > child; touch started; wait")
        self.wait_for_file("started")
        child = int((self.home / "child").read_text())
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=30), 130)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_a_second_signal_still_stops_a_command_that_ignores_the_first(self) -> None:
        self.set_small(small=True)
        process = self.start("--", "trap '' TERM; echo $$ > child; touch started; while :; do sleep 0.2; done")
        self.wait_for_file("started")
        child = int((self.home / "child").read_text())
        process.send_signal(signal.SIGTERM)
        time.sleep(1)
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=30), 130)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_stopping_lets_a_nested_run_stop_its_own_command(self) -> None:
        self.set_small(small=True)
        off = f"{sys.executable} {self.off}"
        inner = "echo $$ > child; touch started; while :; do sleep 0.2; done"
        process = self.start("--", f"{off} local -- '{inner}'; :")
        self.wait_for_file("started")
        child = int((self.home / "child").read_text())
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=30), 130)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_8_gb_or_less_is_always_small_and_a_repo_can_raise_the_limit(self) -> None:
        cases = ((6, None, True), (8, None, True), (16, None, False), (16, 16, True), (64, 16, False), (8, 0, True))
        for gigabytes, limit_gb, small in cases:
            sizes = {"SC_PAGE_SIZE": 4096, "SC_PHYS_PAGES": gigabytes * 262144}
            with (
                self.subTest(gigabytes=gigabytes, limit_gb=limit_gb),
                mock.patch.object(os, "sysconf", side_effect=sizes.__getitem__),
            ):
                self.assertIs(local.small_machine(limit_gb), small)

    def test_low_memory_holds_a_command_back(self) -> None:
        self.set_small(small=True)
        with (
            mock.patch.dict(os.environ, self.env, clear=True),
            mock.patch.object(local, "small_machine", return_value=True),
            mock.patch.object(local, "POLL_S", 0.01),
            mock.patch.object(local, "_has_free_memory", return_value=False),
            self.assertRaisesRegex(local.QueueTimeout, "free memory"),
            local.local_slot(0.05, None),
        ):
            self.fail("the slot was given out")
        with (
            mock.patch.dict(os.environ, self.env, clear=True),
            mock.patch.object(local, "small_machine", return_value=True),
            mock.patch.object(local, "_has_free_memory", return_value=True),
            local.local_slot(0.05, None) as slot_env,
        ):
            self.assertEqual(slot_env, {"OFF_HOLDS_LOCAL_SLOT": "1"})


if __name__ == "__main__":
    unittest.main()
