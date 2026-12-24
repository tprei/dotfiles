import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / ".local" / "share" / "off"))

from offload.report import error_report, task_report

PASSING = "".join(f" ✓ src/file{index}.test.ts (3 tests) 5ms\n" for index in range(300))


class TaskReportTest(unittest.TestCase):
    def test_a_passing_task_shows_only_its_last_lines(self) -> None:
        log = f"Uploaded /tmp/off-env-1.env\n{PASSING}\n Test Files  300 passed (300)\n"
        self.assertEqual(
            task_report(log, 0, []),
            [
                " ✓ src/file295.test.ts (3 tests) 5ms",
                " ✓ src/file296.test.ts (3 tests) 5ms",
                " ✓ src/file297.test.ts (3 tests) 5ms",
                " ✓ src/file298.test.ts (3 tests) 5ms",
                " ✓ src/file299.test.ts (3 tests) 5ms",
                " Test Files  300 passed (300)",
            ],
        )

    def test_a_passing_task_keeps_its_test_count_above_a_coverage_table(self) -> None:
        table = "".join(f"src/file{index}.ts | 100 | 100 |\n" for index in range(50))
        report = task_report(f"{PASSING}      Tests  1834 passed (1834)\n{table}", 0, [])
        self.assertEqual(report[0], "      Tests  1834 passed (1834)")
        self.assertEqual(len(report), 7)

    def test_a_failure_far_above_the_end_is_shown_with_the_lines_around_it(self) -> None:
        log = f"{PASSING} FAIL  src/a.test.ts > adds\nAssertionError: expected 1 to be 2\n{PASSING}"
        report = task_report(log, 1, [])
        self.assertEqual(
            report[:11],
            [
                "...",
                " ✓ src/file292.test.ts (3 tests) 5ms",
                " ✓ src/file293.test.ts (3 tests) 5ms",
                " ✓ src/file294.test.ts (3 tests) 5ms",
                " ✓ src/file295.test.ts (3 tests) 5ms",
                " ✓ src/file296.test.ts (3 tests) 5ms",
                " ✓ src/file297.test.ts (3 tests) 5ms",
                " ✓ src/file298.test.ts (3 tests) 5ms",
                " ✓ src/file299.test.ts (3 tests) 5ms",
                " FAIL  src/a.test.ts > adds",
                "AssertionError: expected 1 to be 2",
            ],
        )
        self.assertEqual(report[-1], " ✓ src/file299.test.ts (3 tests) 5ms")
        self.assertEqual(len(report), 66)

    def test_the_reason_is_shown_whether_it_comes_before_or_after_the_failure(self) -> None:
        for reason, log in (
            (
                "KeyError: 'missing user'",
                (
                    "ERROR: test_load (test_a.LoadTest.test_load)\n-----\nTraceback (most recent call last):\n"
                    '  File "/work/test_a.py", line 9, in test_load\n    load()\nKeyError: \'missing user\'\n'
                ),
            ),
            (
                "TypeError: undefined is not an object (evaluating 'u.name')",
                (
                    "TypeError: undefined is not an object (evaluating 'u.name')\n"
                    "      at <anonymous> (/work/a.test.ts:3:12)\n(fail) reads user name [0.33ms]\n"
                ),
            ),
            (
                "    a_test.go:3: Sum(1,1) = 2, want 3",
                "=== RUN   TestSum\n    a_test.go:3: Sum(1,1) = 2, want 3\n--- FAIL: TestSum (0.00s)\n",
            ),
        ):
            with self.subTest(reason=reason):
                self.assertIn(reason, task_report(f"{PASSING}{log}{PASSING}", 1, []))

    def test_errors_from_passing_tests_do_not_push_out_the_real_failure(self) -> None:
        expected = "".join(f"error: expected failure {index}\n{PASSING}" for index in range(45))
        report = task_report(f"{expected}(fail) rejects a bad token\n{PASSING}", 1, [])
        self.assertIn("(fail) rejects a bad token", report)
        self.assertIn("error: expected failure 0", report)
        self.assertEqual(report[-1], "... 15 more lines like these in the full log")

    def test_a_long_diff_does_not_push_out_later_failures(self) -> None:
        diff = "".join(f"E         {{'id': {index}, 'name': 'user {index}'}},\nE     \n" for index in range(900))
        log = f"E       AssertionError: users differ\n{diff}{PASSING}E       KeyError: 'missing-user'\n{PASSING}"
        report = task_report(log, 1, [])
        self.assertIn("E       AssertionError: users differ", report)
        self.assertIn("E       KeyError: 'missing-user'", report)

    def test_a_report_stays_small_when_every_line_is_a_long_error(self) -> None:
        log = "".join(f"src/a{index}.ts(3,5): error TS2322: {'x' * 900}\n" for index in range(500))
        report = task_report(log, 1, [])
        self.assertLess(sum(len(line) for line in report), 35_000)
        self.assertRegex(report[-1], r"^\.\.\. \d+ more lines like these in the full log$")

    def test_each_tool_s_failure_line_is_found(self) -> None:
        for line in (
            "[error] src/a.ts: SyntaxError: Variable declaration expected. (1:7)",
            "a.py:3:5 - error: Import \"foo\" could not be resolved",
            "p10/a_test.go:3:29: undefined: undefinedThing",
            "F401 [*] `os` imported but unused",
            "In install.sh line 4:",
            "panic: ledger out of balance",
            "  1) [chromium] › a.spec.ts:73:5 › opens the menu",
            "  ● adds two numbers",
            "src/a.ts(3,5): error TS2339: Property 'x' does not exist on type 'Y'.",
            "src/a.ts:3:5 - error TS2339: Property 'x' does not exist on type 'Y'.",
            "pkg/a.py:3: error: Incompatible return value type",
            "FAIL: test_sum (test_a.SumTest.test_sum)",
            "E   assert 1 == 2",
            "FAILED tests/test_a.py::test_sum - assert 1 == 2",
            "(fail) adds two numbers [0.12ms]",
            "error: expect(received).toBe(expected)",
            "error[E0308]: mismatched types",
            "test sums::adds ... FAILED",
            "thread 'main' panicked at src/main.rs:2:5:",
            "--- FAIL: TestSum (0.00s)",
            "not ok 3 - adds",
            "✖ adds two numbers (1.2ms)",
        ):
            with self.subTest(line=line):
                self.assertIn(line, task_report(f"{PASSING}{line}\n{PASSING}", 1, []))

    def test_a_lint_error_keeps_the_path_of_its_file(self) -> None:
        warnings = "".join(f"  {row}:1  warning  Unexpected console  no-console\n" for row in range(1, 60))
        log = f"/work/src/a.ts\n{warnings}  60:5  error  'x' is never used  no-unused-vars\n\n{PASSING}"
        report = task_report(log, 1, [])
        self.assertEqual(report[:3], ["/work/src/a.ts", "...", "  52:1  warning  Unexpected console  no-console"])
        self.assertIn("  60:5  error  'x' is never used  no-unused-vars", report)

    def test_hidden_failures_are_counted(self) -> None:
        failures = "".join(f"FAILED tests/test_a.py::test_{index}\n{PASSING}" for index in range(50))
        report = task_report(failures, 1, [])
        self.assertIn("FAILED tests/test_a.py::test_0", report)
        self.assertIn("FAILED tests/test_a.py::test_30", report)
        self.assertLess(len(report), 400)
        self.assertRegex(report[-1], r"^\.\.\. \d+ more lines like these in the full log$")

    def test_only_a_failed_step_shows_more_than_its_end(self) -> None:
        tests = "".join(f"[test] {line}\n" for line in PASSING.splitlines())
        log = (
            f"[types] src/a.ts(3,5): error TS2339: missing\n{tests}[test]  Test Files  300 passed (300)\n"
            "[types] exited 2\n[test] exited 0\n"
        )
        report = task_report(log, 2, ["types", "test"])
        self.assertEqual(report[:3], ["[types] exited 2", "src/a.ts(3,5): error TS2339: missing", "[test] exited 0"])
        self.assertEqual(report[-1], " Test Files  300 passed (300)")
        self.assertEqual(len(report), 9)

    def test_a_killed_parallel_task_names_steps_without_a_result(self) -> None:
        log = "[quick] quick-done\n[hang] waiting for the server\nbash: line 1: 42 Killed\n"
        self.assertEqual(
            task_report(log, 137, ["quick", "hang"]),
            [
                "[quick] has no exit code",
                "quick-done",
                "[hang] has no exit code",
                "waiting for the server",
                "bash: line 1: 42 Killed",
            ],
        )

    def test_colors_and_overwritten_progress_are_dropped(self) -> None:
        log = "[build] 10%\r50%\r\x1b[32m100%\x1b[0m\r\n[build] \x1b[31merror: no space left\x1b[0m\n[build] exited 1\n"
        self.assertEqual(task_report(log, 1, ["build"]), ["[build] exited 1", "100%", "error: no space left"])

    def test_a_very_long_line_is_cut(self) -> None:
        self.assertEqual(task_report("x" * 9000, 1, []), ["x" * 300 + "..."])


class ErrorReportTest(unittest.TestCase):
    def test_setup_output_is_kept(self) -> None:
        log = f"{PASSING}[setup] npm ERR! 404 Not Found\noff: error: setup failed on off-host-repo-1\n"
        report = error_report(log)
        self.assertEqual(report[-2:], ["[setup] npm ERR! 404 Not Found", "off: error: setup failed on off-host-repo-1"])
        self.assertEqual(len(report), 40)


if __name__ == "__main__":
    unittest.main()
