import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ON = Path(__file__).resolve().parents[1] / ".local" / "bin" / "on"
FAKE_SSH = """#!/usr/bin/env bash
while [[ "$1" == -* ]]; do
  if [[ "$1" == -E ]]; then log="$2"; fi
  shift 2
done
if [[ "$1" == down ]]; then
  echo "ssh: connect to host down port 22: Connection timed out" > "$log"
  exit 255
fi
cd "$HOME" && sh -c "$2"
status=$?
if [[ "$1" == drops ]]; then exit 255; fi
exit "$status"
"""


class OnTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        self.home = root / "home"
        (self.home / "my repo").mkdir(parents=True)
        ssh = root / "bin" / "ssh"
        ssh.parent.mkdir()
        ssh.write_text(FAKE_SSH)
        ssh.chmod(0o755)
        self.env = {**os.environ, "HOME": str(self.home), "PATH": f"{ssh.parent}:{os.environ['PATH']}", "TMPDIR": str(root)}

    def on(self, *args, stdin=""):
        return subprocess.run([ON, *args], input=stdin, capture_output=True, text=True, env=self.env, timeout=30, check=False)

    def test_script_reaches_bash_unchanged(self):
        result = self.on("box", """x='a "b" $c'; echo "=== $x *none*"; [[ -n $BASH ]] && echo bash""")
        self.assertEqual(result.stdout, '=== a "b" $c *none*\nbash\n')

    def test_several_arguments_stay_separate(self):
        self.assertEqual(self.on("box", "printf", "%s|", "a b", "it's", "$HOME", "*").stdout, "a b|it's|$HOME|*|")

    def test_streams_and_exit_status_pass_through(self):
        result = self.on("box", "echo out; echo err >&2; exit 7")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("out\n", "err\n", 7))

    def test_standard_input_reaches_the_command(self):
        self.assertEqual(self.on("box", "tr a-z A-Z", stdin="payload").stdout, "PAYLOAD")

    def test_dash_reads_the_script_from_standard_input(self):
        self.assertEqual(self.on("box", "-", stdin="cat <<EOF\none $((1 + 1))\nEOF\n").stdout, "one 2\n")

    def test_directory_from_the_local_home_maps_to_the_remote_home(self):
        for path in ("~/my repo", f"{self.home}/my repo"):
            self.assertEqual(self.on("-C", path, "box", "pwd").stdout, f"{self.home}/my repo\n")

    def test_missing_directory_stops_before_the_command(self):
        result = self.on("-C", "~/absent", "box", "echo ran")
        self.assertEqual((result.stdout, result.returncode), ("", 1))

    def test_timeout_stops_the_command(self):
        self.assertEqual(self.on("--timeout", "1", "box", "sleep 20").returncode, 124)

    def test_command_ignoring_the_timeout_is_killed(self):
        result = self.on("--timeout", "1", "box", "trap '' TERM; while :; do sleep 0.2; done")
        self.assertEqual(result.returncode, 137)

    def test_unreachable_host_is_named(self):
        result = self.on("down", "true")
        self.assertEqual(result.returncode, 255)
        self.assertIn("on: could not reach down, nothing ran: ssh: connect to host down", result.stderr)

    def test_connection_lost_without_an_ssh_message_is_not_the_commands_exit(self):
        result = self.on("drops", "echo partial")
        self.assertEqual((result.stdout, result.returncode), ("partial\n", 255))
        self.assertIn("the command may have run", result.stderr)
        report = json.loads(self.on("--json", "drops", "echo partial").stdout)
        self.assertEqual((report["outcome"], report["exit"], report["stdout"]), ("connection_lost", None, "partial\n"))

    def test_command_exiting_255_is_told_apart_from_ssh_failing(self):
        report = json.loads(self.on("--json", "box", "echo hi; exit 255").stdout)
        self.assertEqual((report["outcome"], report["exit"], report["stdout"]), ("finished", 254, "hi\n"))

    def test_json_reports_an_unreachable_host(self):
        report = json.loads(self.on("--json", "down", "true").stdout)
        self.assertEqual((report["outcome"], report["exit"]), ("not_started", None))
        self.assertIn("Connection timed out", report["error"])

    def test_empty_directory_is_refused(self):
        result = self.on("-C", "", "box", "echo ran")
        self.assertEqual((result.stdout, result.returncode), ("", 2))

    def test_json_shortens_long_output_and_keeps_a_full_copy(self):
        report = json.loads(self.on("--json", "box", "echo first; head -c 50000 /dev/zero | tr '\\0' x; echo; echo last").stdout)
        self.assertLess(len(report["stdout"]), 21_000)
        self.assertTrue(report["stdout"].startswith("first\n"))
        self.assertTrue(report["stdout"].endswith("last\n"))
        self.assertEqual(len(Path(report["stdout_file"]).read_text()), 50_012)

    def test_options_after_the_host_are_refused(self):
        result = self.on("box", "--json", "true")
        self.assertEqual(result.returncode, 2)
        self.assertIn("options go before HOST", result.stderr)

    def test_host_that_looks_like_an_ssh_option_is_refused(self):
        for args in (("-oProxyCommand=touch ran", "true"), ("--", "-oProxyCommand=touch ran", "box", "true")):
            result = self.on(*args)
            self.assertEqual(result.returncode, 2)
            self.assertIn("HOST cannot start with -", result.stderr)

    def test_shell_syntax_in_the_directory_is_not_run(self):
        for path in ("$(touch ran)", '~/x"; touch ran; "'):
            self.assertEqual(self.on("-C", path, "box", "true").returncode, 1)
        self.assertEqual(list(self.home.rglob("ran")), [])

    def test_oversized_script_is_refused(self):
        result = self.on("box", "-", stdin="#" * 95_000)
        self.assertEqual(result.returncode, 1)
        self.assertIn("scp", result.stderr)


if __name__ == "__main__":
    unittest.main()
