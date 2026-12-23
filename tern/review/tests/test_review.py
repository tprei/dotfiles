from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import review


def hunk(path: str, old: list[str], new: list[str]) -> tuple[bool, float]:
    lines = [review.marker("@@ -1 +1 @@")]
    lines.extend({"sign": "-", "old": index + 1, "new": None, "text": text} for index, text in enumerate(old))
    lines.extend({"sign": "+", "old": None, "new": index + 1, "text": text} for index, text in enumerate(new))
    ranked = review.rank(review.finish(path, "M", lines, ""), False)
    return ranked["hunks"][0]["trivial"], ranked["score"]


def scored(*scores: float) -> list[str]:
    files = [{"path": f"f{index:02}", "score": score} for index, score in enumerate(scores)]
    return [file["path"] for file in review.select(files) if file["important"]]


class Kind(unittest.TestCase):
    def kind(self, path: str, text: str = "value = 1", marked: bool = False) -> str:
        lines = [review.marker("@@ -0,0 +1 @@"), {"sign": "+", "old": None, "new": 1, "text": text}]
        return review.rank(review.finish(path, "A", lines, ""), marked)["kind"]

    def test_kinds(self) -> None:
        cases = {
            "src/app.ts": "code",
            "tern/review/review.py": "code",
            "package.json": "config",
            "justfile": "config",
            "src/theme.css": "config",
            ".github/workflows/ci.yml": "config",
            "src/app.test.ts": "test",
            "pkg/thing_test.go": "test",
            "tests/scenario.txt": "test",
            "README.md": "docs",
            "docs/guide.txt": "docs",
            "Cargo.lock": "generated",
            "pnpm-lock.yaml": "generated",
            "web/app.min.js": "generated",
            "ui/__snapshots__/a.ts.snap": "generated",
            "vendor/lib/a.go": "generated",
        }
        self.assertEqual({path: self.kind(path) for path in cases}, cases)

    def test_very_long_lines_are_generated_except_in_docs(self) -> None:
        self.assertEqual(self.kind("src/data.ts", "x" * 2000), "generated")
        self.assertEqual(self.kind("notes.md", "x" * 2000), "docs")

    def test_attribute_marks_generated(self) -> None:
        self.assertEqual(self.kind("src/api.ts", marked=True), "generated")

    def test_generated_scores_zero(self) -> None:
        lines = [review.marker("@@ -0,0 +1 @@"), {"sign": "+", "old": None, "new": 1, "text": "a"}]
        self.assertEqual(review.rank(review.finish("yarn.lock", "A", lines, ""), False)["score"], 0)


class Trivial(unittest.TestCase):
    def assert_trivial(self, path: str, old: list[str], new: list[str]) -> None:
        self.assertTrue(hunk(path, old, new)[0], f"{path}: {old} -> {new}")

    def assert_real(self, path: str, old: list[str], new: list[str]) -> None:
        self.assertFalse(hunk(path, old, new)[0], f"{path}: {old} -> {new}")

    def test_typescript(self) -> None:
        self.assert_trivial("a.ts", ["  const a = [1, 2]"], ["const a = [", "  1, 2]"])
        self.assert_trivial("a.ts", ["import { a } from './a'"], ["import {", "  a,", "  b,", "} from './a'"])
        self.assert_trivial("a.ts", ["// old"], ["/**", " * new", " */", ""])
        self.assert_trivial("a.js", [], ["const fs = require('fs')"])
        self.assert_real("a.ts", ["const a = 'x y'"], ["const a = 'xy'"])
        self.assert_real("a.ts", [], ["// @ts-ignore"])
        self.assert_real("a.ts", [], ["export * from './b'"])
        self.assert_real("a.ts", [], ["const a = await import('./a')"])
        self.assert_real("a.ts", [], ["/* note */ run()"])

    def test_python(self) -> None:
        self.assert_trivial("a.py", [], ["import os", "from a import (", "    b,", ")", "# note"])
        self.assert_trivial("a.py", ["x = 1   "], ["x = 1", ""])
        self.assert_real("a.py", ["    return x"], ["return x"])
        self.assert_real("a.py", [], ["#!/usr/bin/env python3"])

    def test_rust(self) -> None:
        self.assert_trivial("a.rs", ["use a::b;"], ["use a::{", "    b,", "    c,", "};", "/// Docs."])
        self.assert_real("a.rs", [], ["pub use a::b;"])
        self.assert_real("a.rs", ["*total = 1;"], ["*total = 2;"])

    def test_go(self) -> None:
        self.assert_trivial("a.go", ['import "os"'], ["import (", '\t"os"', '\tlog "x/log"', ")", "// note"])
        self.assert_trivial("a.go", [], ['\t"path/filepath"'])
        self.assert_real("a.go", [], ["//go:build linux"])
        self.assert_real("a.go", [], ['\t"a",'])

    def test_lua_and_luau(self) -> None:
        self.assert_trivial("a.luau", ["-- old"], ['local store = require("./store")', "--[[", "block", "]]"])
        self.assert_trivial("a.lua", ["local x={1,2}"], ["local x = { 1, 2 }"])
        self.assert_real("a.luau", ["--!nonstrict"], ["--!strict"])
        self.assert_real("a.lua", ["local x = 1"], ["local x = 2"])

    def test_shell(self) -> None:
        self.assert_trivial("a.sh", ["echo a"], ["  echo a", "# note", "source ./env.sh"])
        self.assert_real("a.sh", ["a=b"], ["a = b"])
        self.assert_real("a.sh", ["#!/bin/sh"], ["#!/bin/bash"])

    def test_css(self) -> None:
        self.assert_trivial("a.css", ["a { color: red }"], ["  a { color: red }", "/* note */", '@import "b.css";'])
        self.assert_real("a.css", ["a :hover { x: 1 }"], ["a:hover { x: 1 }"])

    def test_moving_a_line_is_not_trivial(self) -> None:
        lines = [
            review.marker("@@ -1,2 +1,2 @@"),
            {"sign": "-", "old": 1, "new": None, "text": "run()"},
            {"sign": " ", "old": 2, "new": 1, "text": "stop()"},
            {"sign": "+", "old": None, "new": 2, "text": "run()"},
        ]
        self.assertFalse(review.rank(review.finish("a.ts", "M", lines, ""), False)["hunks"][0]["trivial"])

    def test_score_grows_slowly_and_counts_branches(self) -> None:
        self.assertEqual(hunk("a.ts", [], ["a()"] * 4)[1], 2.0)
        self.assertEqual(hunk("a.ts", [], ["if (a) b()"] * 4)[1], 4.0)


class Cut(unittest.TestCase):
    def test_stops_at_eighty_percent(self) -> None:
        self.assertEqual(scored(40, 30, 10, 9, 5, 3, 3), ["f00", "f01", "f02"])
        self.assertEqual(scored(30, 25, 20, 10, 10, 5), ["f00", "f01", "f02", "f03"])

    def test_at_least_three(self) -> None:
        self.assertEqual(scored(97, 1, 1, 1), ["f00", "f01", "f02"])

    def test_at_most_eight(self) -> None:
        self.assertEqual(len(scored(*[1.0] * 20)), 8)

    def test_leaves_out_files_without_a_score(self) -> None:
        self.assertEqual(scored(5, 0, 0, 0), ["f00"])

    def test_nothing_scoring_shows_everything(self) -> None:
        self.assertEqual(scored(*[0.0] * 10), [f"f{index:02}" for index in range(10)])


class Repository(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.git("init", "-q", "-b", "main")

    def git(self, *args: str) -> None:
        subprocess.run(
            ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", *args],
            check=True,
            capture_output=True,
        )

    def write(self, path: str, content: str | bytes) -> None:
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content if isinstance(content, bytes) else content.encode())

    def commit(self) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "c")

    def files(self) -> dict[str, dict[str, Any]]:
        return {file["path"]: file for file in review.review(str(self.root), "main")["files"]}

    def test_rename_binary_untracked_and_attributes(self) -> None:
        self.write(".gitattributes", "api.ts linguist-generated\n")
        self.write("old.ts", "const a = 1\n" * 20)
        self.write("image.png", b"\x00\x01")
        self.write("api.ts", "a()\n")
        self.write("real.ts", "a()\n")
        self.commit()
        self.git("checkout", "-q", "-b", "work")
        self.git("mv", "old.ts", "new.ts")
        self.write("image.png", b"\x00\x02")
        self.write("api.ts", "b()\n")
        self.write("real.ts", "b()\n")
        self.commit()
        self.write("fresh.ts", "if (a) {\n  b()\n}\n")
        files = self.files()
        self.assertEqual(
            {path: (file["status"], file["kind"], file["important"]) for path, file in files.items()},
            {
                "fresh.ts": ("A", "code", True),
                "real.ts": ("M", "code", True),
                "api.ts": ("M", "generated", False),
                "image.png": ("M", "generated", False),
                "new.ts": ("R", "generated", False),
            },
        )
        self.assertEqual(list(files)[:2], ["fresh.ts", "real.ts"])

    def test_whitespace_only_change_is_ranked_as_generated(self) -> None:
        self.write("a.ts", "if (a) {\nb()\n}\n")
        self.commit()
        self.git("checkout", "-q", "-b", "work")
        self.write("a.ts", "if (a) {\n    b()\n}\n")
        file = self.files()["a.ts"]
        self.assertEqual((file["kind"], file["score"], file["important"]), ("generated", 0, True))


if __name__ == "__main__":
    unittest.main()
