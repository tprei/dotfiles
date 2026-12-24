import importlib.machinery
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).resolve().parents[2] / "tern" / "review" / "review.py"
LOADER = importlib.machinery.SourceFileLoader("tern_review", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("tern_review", LOADER)
tern_review = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(tern_review)

MODIFIED = """diff --git a/src/cache.ts b/src/cache.ts
index 1111111..2222222 100644
--- a/src/cache.ts
+++ b/src/cache.ts
@@ -1,4 +1,4 @@
 export function cacheKey(user: string, page: number) {
-  return user
+  return `${user}:${page}`
 }
 
@@ -10,3 +10,4 @@ export function clear() {
 \tstore.clear()
 }
+export const TTL = 60
\\ No newline at end of file
"""

ADDED = """diff --git a/notes.md b/notes.md
new file mode 100644
index 0000000..3333333
--- /dev/null
+++ b/notes.md
@@ -0,0 +1,2 @@
+# Notes
+one
"""

DELETED = """diff --git a/old.sh b/old.sh
deleted file mode 100755
index 4444444..0000000
--- a/old.sh
+++ /dev/null
@@ -1,2 +0,0 @@
-#!/bin/sh
-echo old
"""

RENAMED = """diff --git a/lib/a.py b/lib/b.py
similarity index 80%
rename from lib/a.py
rename to lib/b.py
index 5555555..6666666 100644
--- a/lib/a.py
+++ b/lib/b.py
@@ -3,2 +3,2 @@ def f():
     x = 1
-    return x
+    return x + 1
"""


def signs(file):
    return [(line["sign"], line["old"], line["new"]) for line in file["lines"]]


class ParseDiffTest(unittest.TestCase):
    def test_modified_file_with_two_hunks(self):
        (parsed,) = tern_review.parse_diff(MODIFIED)
        file = tern_review.rank(parsed, False)
        self.assertEqual(file["path"], "src/cache.ts")
        self.assertEqual(file["status"], "M")
        self.assertEqual(file["lang"], "typescript")
        self.assertEqual((file["added"], file["removed"]), (2, 1))
        self.assertEqual(file["hunks"], [{"at": 1, "trivial": False}, {"at": 7, "trivial": False}])
        self.assertEqual(
            signs(file),
            [
                ("@", None, None),
                (" ", 1, 1),
                ("-", 2, None),
                ("+", None, 2),
                (" ", 3, 3),
                (" ", 4, 4),
                ("@", None, None),
                (" ", 10, 10),
                (" ", 11, 11),
                ("+", None, 12),
            ],
        )
        self.assertEqual(file["lines"][3]["text"], "  return `${user}:${page}`")
        self.assertEqual(file["lines"][7]["text"], "    store.clear()")
        self.assertEqual(file["lines"][6]["text"], "@@ -10,3 +10,4 @@ export function clear() {")

    def test_new_file(self):
        (file,) = tern_review.parse_diff(ADDED)
        self.assertEqual((file["path"], file["status"], file["lang"]), ("notes.md", "A", "markdown"))
        self.assertEqual(signs(file), [("@", None, None), ("+", None, 1), ("+", None, 2)])

    def test_deleted_file(self):
        (file,) = tern_review.parse_diff(DELETED)
        self.assertEqual((file["path"], file["status"], file["lang"]), ("old.sh", "D", "bash"))
        self.assertEqual((file["added"], file["removed"]), (0, 2))
        self.assertEqual(signs(file), [("@", None, None), ("-", 1, None), ("-", 2, None)])

    def test_rename_with_changes(self):
        (file,) = tern_review.parse_diff(RENAMED)
        self.assertEqual((file["path"], file["status"], file["lang"]), ("lib/b.py", "R", "python"))
        self.assertEqual(signs(file), [("@", None, None), (" ", 3, 3), ("-", 4, None), ("+", None, 4)])

    def test_several_files_keep_order_and_distinct_digests(self):
        files = tern_review.parse_diff(MODIFIED + ADDED + DELETED)
        self.assertEqual([file["path"] for file in files], ["src/cache.ts", "notes.md", "old.sh"])
        self.assertEqual(len({file["digest"] for file in files}), 3)

    def test_digest_changes_with_the_patch(self):
        (before,) = tern_review.parse_diff(ADDED)
        (after,) = tern_review.parse_diff(ADDED + "+two\n")
        self.assertNotEqual(before["digest"], after["digest"])

    def test_binary_file(self):
        text = "diff --git a/logo.png b/logo.png\nindex 1..2 100644\nBinary files a/logo.png and b/logo.png differ\n"
        (parsed,) = tern_review.parse_diff(text)
        file = tern_review.rank(parsed, False)
        self.assertEqual(file["path"], "logo.png")
        self.assertEqual([line["text"] for line in file["lines"]], ["Binary file"])
        self.assertEqual(file["hunks"], [])

    def test_long_file_is_capped(self):
        body = "".join(f"+line {n}\n" for n in range(2100))
        text = f"diff --git a/big.txt b/big.txt\nnew file mode 100644\n--- /dev/null\n+++ b/big.txt\n@@ -0,0 +1,2100 @@\n{body}"
        (parsed,) = tern_review.parse_diff(text)
        file = tern_review.rank(parsed, False)
        self.assertEqual(len(file["lines"]), 2001)
        self.assertEqual(file["lines"][-1]["text"], "… 101 more lines")
        self.assertEqual(file["added"], 2100)

    def test_path_with_a_space_drops_the_tab_git_appends(self):
        text = (
            "diff --git a/my file.txt b/my file.txt\nindex 1..2 100644\n--- a/my file.txt\t\n+++ b/my file.txt\t\n"
            "@@ -1 +1 @@\n-a\n+b\n"
        )
        (file,) = tern_review.parse_diff(text)
        self.assertEqual(file["path"], "my file.txt")

    def test_quoted_path_is_unquoted(self):
        text = (
            'diff --git "a/q\\"uote.md" "b/q\\"uote.md"\nindex 1..2 100644\n--- "a/q\\"uote.md"\n+++ "b/q\\"uote.md"\n'
            "@@ -1 +1 @@\n-a\n+b\n"
        )
        (file,) = tern_review.parse_diff(text)
        self.assertEqual((file["path"], file["lang"]), ('q"uote.md', "markdown"))

    def test_mode_only_change_keeps_a_path_with_spaces(self):
        text = "diff --git a/a b/c.sh b/a b/c.sh\nold mode 100644\nnew mode 100755\n"
        (parsed,) = tern_review.parse_diff(text)
        file = tern_review.rank(parsed, False)
        self.assertEqual((file["path"], file["lines"], file["hunks"]), ("a b/c.sh", [], []))

    def test_crlf_content_loses_the_carriage_return(self):
        text = "diff --git a/w.txt b/w.txt\n--- a/w.txt\n+++ b/w.txt\n@@ -1 +1 @@\n-old\r\n+new\r\n"
        (file,) = tern_review.parse_diff(text)
        self.assertEqual([line["text"] for line in file["lines"][1:]], ["old", "new"])

    def test_empty_diff(self):
        self.assertEqual(tern_review.parse_diff(""), [])


class UntrackedFileTest(unittest.TestCase):
    def test_whole_file_is_an_addition(self):
        file = tern_review.rank(tern_review.untracked_file("docs/new.toml", 'a = 1\n\tb = "x"\n'), False)
        self.assertEqual((file["path"], file["status"], file["lang"]), ("docs/new.toml", "A", "toml"))
        self.assertEqual((file["added"], file["removed"]), (2, 0))
        self.assertEqual(file["hunks"], [{"at": 1, "trivial": False}])
        self.assertEqual(signs(file), [("@", None, None), ("+", None, 1), ("+", None, 2)])
        self.assertEqual(file["lines"][2]["text"], '    b = "x"')


class ReviewRepoTest(unittest.TestCase):
    def run_git(self, root, *args):
        subprocess.run(
            ["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
            check=True,
            capture_output=True,
        )

    def test_branch_shows_committed_uncommitted_and_untracked_changes(self):
        with tempfile.TemporaryDirectory() as root:
            self.run_git(root, "init", "-q", "-b", "main")
            Path(root, "a.txt").write_text("one\n")
            self.run_git(root, "add", "a.txt")
            self.run_git(root, "commit", "-q", "-m", "base")
            self.run_git(root, "checkout", "-q", "-b", "feature")
            Path(root, "a.txt").write_text("one\ntwo\n")
            self.run_git(root, "commit", "-q", "-am", "committed")
            Path(root, "a.txt").write_text("one\ntwo\nthree\n")
            Path(root, "new.txt").write_text("fresh\n")
            result = tern_review.review(root, "")
            self.assertEqual((result["branch"], result["base"]), ("feature", "main"))
            by_path = {file["path"]: file for file in result["files"]}
            self.assertEqual(sorted(by_path), ["a.txt", "new.txt"])
            self.assertEqual((by_path["a.txt"]["added"], by_path["a.txt"]["removed"]), (2, 0))
            self.assertEqual(by_path["new.txt"]["status"], "A")

    def test_named_base_limits_the_diff_to_the_child_branch(self):
        with tempfile.TemporaryDirectory() as root:
            self.run_git(root, "init", "-q", "-b", "main")
            Path(root, "a.txt").write_text("one\n")
            self.run_git(root, "add", "a.txt")
            self.run_git(root, "commit", "-q", "-m", "base")
            self.run_git(root, "checkout", "-q", "-b", "parent")
            Path(root, "p.txt").write_text("parent\n")
            self.run_git(root, "add", "p.txt")
            self.run_git(root, "commit", "-q", "-m", "parent")
            self.run_git(root, "checkout", "-q", "-b", "child")
            Path(root, "c.txt").write_text("child\n")
            self.run_git(root, "add", "c.txt")
            self.run_git(root, "commit", "-q", "-m", "child")
            result = tern_review.review(root, "parent")
            self.assertEqual(result["base"], "parent")
            self.assertEqual([file["path"] for file in result["files"]], ["c.txt"])

    def test_not_a_repository(self):
        with tempfile.TemporaryDirectory() as root:
            self.assertEqual(tern_review.review(root, ""), {"error": "Not a git repository"})


if __name__ == "__main__":
    unittest.main()
