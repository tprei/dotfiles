import importlib.machinery
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).resolve().parents[2] / "tern" / "workspace" / "prs.py"
LOADER = importlib.machinery.SourceFileLoader("tern_prs", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("tern_prs", LOADER)
tern_prs = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(tern_prs)


def pull(number, head, base, **fields):
    entry = {
        "number": number,
        "title": f"PR {number}",
        "url": f"https://github.com/o/r/pull/{number}",
        "headRefName": head,
        "baseRefName": base,
        "isDraft": False,
        "reviewDecision": "",
        "headRefOid": f"sha{number}",
        "statusCheckRollup": [],
    }
    entry.update(fields)
    return entry


def check_run(conclusion, status="COMPLETED"):
    return {
        "__typename": "CheckRun",
        "name": "build",
        "status": status,
        "conclusion": conclusion,
        "detailsUrl": "https://ci/build",
    }


class PrStackTest(unittest.TestCase):
    def test_single_pr_entry_has_every_field(self):
        lint = {
            "__typename": "CheckRun",
            "name": "lint",
            "status": "COMPLETED",
            "conclusion": "CANCELLED",
            "targetUrl": "https://ci/lint",
        }
        prs = [pull(184, "feature", "main", reviewDecision="APPROVED", statusCheckRollup=[check_run("SUCCESS"), lint])]
        stack = tern_prs.stack_for(prs, {"feature": "sha184"}, "feature")
        self.assertEqual(
            stack,
            {
                "prs": [
                    {
                        "number": 184,
                        "title": "PR 184",
                        "url": "https://github.com/o/r/pull/184",
                        "branch": "feature",
                        "base": "main",
                        "state": "open",
                        "review": "approved",
                        "ci": "pass",
                        "failed": 0,
                        "passed": 1,
                        "total": 1,
                        "unpushed": False,
                        "current": True,
                        "checks": [
                            {"name": "build", "state": "pass", "url": "https://ci/build"},
                            {"name": "lint", "state": "skipped", "url": "https://ci/lint"},
                        ],
                    }
                ],
                "ci": "pass",
                "label": "#184",
            },
        )

    def test_draft_pull_request_state(self):
        stack = tern_prs.stack_for([pull(301, "x", "main", isDraft=True)], {}, "x")
        self.assertEqual(stack["prs"][0]["state"], "draft")

    def test_unpushed_when_local_head_differs_from_remote(self):
        ahead = tern_prs.stack_for([pull(184, "feature", "main")], {"feature": "local-sha"}, "feature")
        synced = tern_prs.stack_for([pull(184, "feature", "main")], {"feature": "sha184"}, "feature")
        self.assertTrue(ahead["prs"][0]["unpushed"])
        self.assertFalse(synced["prs"][0]["unpushed"])

    def test_chain_is_base_first_and_marks_entered_branch(self):
        prs = [
            pull(203, "c", "b", statusCheckRollup=[check_run("FAILURE")]),
            pull(201, "a", "main"),
            pull(202, "b", "a"),
        ]
        stack = tern_prs.stack_for(prs, {}, "b")
        self.assertEqual([entry["number"] for entry in stack["prs"]], [201, 202, 203])
        self.assertEqual([entry["current"] for entry in stack["prs"]], [False, True, False])
        self.assertEqual(stack["label"], "3 PRs")
        self.assertEqual(stack["ci"], "fail")

    def test_sibling_off_a_middle_branch_is_included(self):
        prs = [
            pull(201, "a", "main"),
            pull(202, "b", "a"),
            pull(203, "c", "b"),
            pull(204, "d", "a"),
        ]
        stack = tern_prs.stack_for(prs, {}, "b")
        self.assertEqual([entry["number"] for entry in stack["prs"]], [201, 202, 203, 204])

    def test_fork_pull_request_from_trunk_does_not_join_stacks(self):
        prs = [
            pull(201, "main", "main", isCrossRepository=True),
            pull(202, "feat", "main"),
            pull(203, "other", "main"),
            pull(204, "feat", "main", isCrossRepository=True),
        ]
        stack = tern_prs.stack_for(prs, {}, "feat")
        self.assertEqual([entry["number"] for entry in stack["prs"]], [202])
        self.assertIsNone(tern_prs.stack_for(prs, {}, "main"))

    def test_cyclic_bases_terminate(self):
        prs = [pull(201, "x", "y"), pull(202, "y", "x")]
        stack = tern_prs.stack_for(prs, {}, "x")
        self.assertEqual([entry["number"] for entry in stack["prs"]], [202, 201])

    def test_branch_without_pull_request_has_no_stack(self):
        prs = [pull(201, "a", "main")]
        self.assertIsNone(tern_prs.stack_for(prs, {}, "unrelated"))
        self.assertIsNone(tern_prs.stack_for(prs, {}, None))

    def test_check_run_states(self):
        self.assertEqual(tern_prs.check_state(check_run("SUCCESS")), "pass")
        self.assertEqual(tern_prs.check_state(check_run("NEUTRAL")), "pass")
        self.assertEqual(tern_prs.check_state(check_run("FAILURE")), "fail")
        self.assertEqual(tern_prs.check_state(check_run("", status="IN_PROGRESS")), "running")
        self.assertEqual(tern_prs.check_state(check_run("CANCELLED")), "skipped")

    def test_status_context_states(self):
        self.assertEqual(tern_prs.check_state({"__typename": "StatusContext", "state": "SUCCESS"}), "pass")
        self.assertEqual(tern_prs.check_state({"__typename": "StatusContext", "state": "FAILURE"}), "fail")
        self.assertEqual(tern_prs.check_state({"__typename": "StatusContext", "state": "PENDING"}), "running")
        self.assertEqual(tern_prs.check_state({"__typename": "StatusContext", "state": "ERROR"}), "fail")

    def test_status_context_uses_context_as_name(self):
        entry = tern_prs.check_entry(
            {"__typename": "StatusContext", "context": "ci/circleci", "state": "PENDING", "targetUrl": "https://ci/x"}
        )
        self.assertEqual(entry, {"name": "ci/circleci", "state": "running", "url": "https://ci/x"})

    def test_worst_ranks_fail_over_running_over_pass(self):
        self.assertEqual(tern_prs.worst(["fail", "pass"]), "fail")
        self.assertEqual(tern_prs.worst(["running", "pass"]), "running")
        self.assertEqual(tern_prs.worst(["pass", "skipped"]), "pass")
        self.assertEqual(tern_prs.worst(["skipped"]), "none")
        self.assertEqual(tern_prs.worst([]), "none")

    def test_review_decision_maps_to_contract_values(self):
        self.assertEqual(tern_prs.review_state("APPROVED"), "approved")
        self.assertEqual(tern_prs.review_state("CHANGES_REQUESTED"), "changes")
        self.assertEqual(tern_prs.review_state("REVIEW_REQUIRED"), "pending")
        self.assertEqual(tern_prs.review_state(""), "none")
        self.assertEqual(tern_prs.review_state(None), "none")

    def test_gh_failure_in_one_repo_keeps_other_repos_answered(self):
        roots = {"/work/a/src": "/work/a", "/work/b": "/work/b", "/tmp/plain": None}
        listings = {"/work/a": [pull(184, "feature", "main")], "/work/b": None}

        def git(cwd, *args):
            if args == ("rev-parse", "--show-toplevel"):
                return roots[cwd]
            if args[0] == "symbolic-ref":
                return "feature"
            return None

        with mock.patch.multiple(tern_prs, git_output=git, list_prs=listings.get):
            stacks = tern_prs.stacks_for(["/work/a/src", "/work/b", "/tmp/plain"])
        self.assertEqual(stacks["/work/a/src"]["label"], "#184")
        self.assertIsNone(stacks["/work/b"])
        self.assertIsNone(stacks["/tmp/plain"])


class PushedHeadsTest(unittest.TestCase):
    def git(self, root, *args):
        done = subprocess.run(
            ["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
            check=True,
            capture_output=True,
            text=True,
        )
        return done.stdout.strip()

    def test_only_a_branch_ahead_of_its_pull_request_counts_as_unpushed(self):
        with tempfile.TemporaryDirectory() as root:
            self.git(root, "init", "-q", "-b", "main")
            Path(root, "a.txt").write_text("one\n")
            self.git(root, "add", "a.txt")
            self.git(root, "commit", "-q", "-m", "first")
            first = self.git(root, "rev-parse", "HEAD")
            self.git(root, "branch", "behind")
            Path(root, "a.txt").write_text("two\n")
            self.git(root, "commit", "-q", "-am", "second")
            second = self.git(root, "rev-parse", "HEAD")
            self.git(root, "branch", "ahead")
            self.git(root, "branch", "unfetched")
            unknown = "f" * 40
            listed = [
                pull(1, "behind", "main", headRefOid=second),
                pull(2, "ahead", "main", headRefOid=first),
                pull(3, "unfetched", "main", headRefOid=unknown),
            ]
            heads = tern_prs.pushed_heads(root, listed, tern_prs.local_heads(root))
            stack = {entry["number"]: entry["unpushed"] for entry in tern_prs.stack_for(listed, heads, "ahead")["prs"]}
            self.assertEqual(stack, {2: True})
            self.assertEqual((heads["behind"], heads["ahead"], heads["unfetched"]), (second, second, unknown))


if __name__ == "__main__":
    unittest.main()
