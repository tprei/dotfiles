#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import subprocess
import sys
from typing import Any

LANGS = {
    ".py": "python",
    ".ts": "typescript",
    ".tsx": "typescript",
    ".js": "javascript",
    ".jsx": "javascript",
    ".mjs": "javascript",
    ".lua": "lua",
    ".luau": "lua",
    ".rs": "rust",
    ".go": "go",
    ".json": "json",
    ".md": "markdown",
    ".toml": "toml",
    ".sh": "bash",
    ".css": "css",
}
HUNK = re.compile(r"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@")
MAX_LINES = 2000
MAX_UNTRACKED_BYTES = 200_000
MAX_UNTRACKED_FILES = 50
TAB = 4

IMPORTANT_SHARE = 0.8
MIN_IMPORTANT = 3
MAX_IMPORTANT = 8
LONG_LINE = 300
BRANCH_WEIGHT = 4
DELETED_SHARE = 0.1
WEIGHTS = {"code": 1.0, "config": 0.7, "test": 0.25, "docs": 0.1, "generated": 0.0}
BRANCH = re.compile(r"\b(if|elif|for|while|switch|case|match|guard|catch|except|throw|raise)\b|&&|\|\||\?\?")

SYNTAX = {
    ".ts": "js",
    ".tsx": "js",
    ".mts": "js",
    ".cts": "js",
    ".js": "js",
    ".jsx": "js",
    ".mjs": "js",
    ".cjs": "js",
    ".py": "py",
    ".rs": "rust",
    ".go": "go",
    ".lua": "lua",
    ".luau": "lua",
    ".sh": "sh",
    ".bash": "sh",
    ".zsh": "sh",
    ".css": "css",
    ".scss": "css",
    ".swift": "swift",
    ".sql": "sql",
    ".toml": "toml",
    ".json": "json",
    ".yaml": "yaml",
    ".yml": "yaml",
}
LINE_COMMENT = {
    "js": "//",
    "rust": "//",
    "go": "//",
    "swift": "//",
    "py": "#",
    "sh": "#",
    "toml": "#",
    "yaml": "#",
    "lua": "--",
    "sql": "--",
}
BLOCK_COMMENT = {
    "swift": ("/*", "*/"),
    "sql": ("/*", "*/"),
    "js": ("/*", "*/"),
    "rust": ("/*", "*/"),
    "go": ("/*", "*/"),
    "css": ("/*", "*/"),
    "lua": ("--[[", "]]"),
}
TOKEN_SYNTAXES = {"js", "rust", "go", "swift", "sql", "lua", "json"}
TOKEN = re.compile(r""""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\\n])*`|\w+|[^\w\s]""")
DIRECTIVE = re.compile(
    r"^(#!|--!|//go:|// ?\+build|//\s*@ts-|/[/*]\s*eslint|#\s*(type:|noqa|pylint:|-\*-)|#\s*shellcheck)"
)
IMPORT = {
    "js": re.compile(r"""^(import\b(?!\s*[.(])|(const|let|var)\s+[\w$\s{},:]+=\s*require\(\s*['"][^'"]+['"]\s*\);?$)"""),
    "py": re.compile(r"^(from\s+[\w.]+\s+import\b|import\s+[\w.])"),
    "rust": re.compile(r"^use\s"),
    "go": re.compile(r"""^(import\s|([\w.]+\s+)?"[\w.\-]+(/[\w.\-]+)*"$)"""),
    "lua": re.compile(r"""^local\s+\w+\s*=\s*require\s*(\(\s*[^()]*\)|["'][^"']*["'])$"""),
    "sh": re.compile(r"^(source|\.)\s+[^;&|]+$"),
    "css": re.compile(r"^@(import|use|forward)\s[^{]*;$"),
    "swift": re.compile(r"^(@testable\s+)?import\s+[\w.]+$"),
}
JS_IMPORT_END = re.compile(r"""(['"]|\))\s*;?\s*(//.*)?$""")
JS_IMPORT_NAME = re.compile(r"^(type\s+)?[\w$]+(\s+as\s+[\w$]+)?\s*,?$")
JS_IMPORT_CLOSE = re.compile(r"""^\}\s*from\s+['"]""")

LOCK_NAMES = {"package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "go.sum", "bun.lockb"}
VENDOR_FOLDERS = {"vendor", "vendored", "third_party", "node_modules", "dist", "__snapshots__", "__generated__"}
GENERATED_NAME = re.compile(r"(\.lock$|\.snap$|\.min\.(js|css)$|\.map$|\.pb\.go$|_pb2\.py$|\.g\.dart$|\.generated\.\w+$)")
TEST_FOLDERS = {"test", "tests", "__tests__", "spec", "specs", "e2e", "fixtures", "testdata", "__mocks__"}
TEST_NAME = re.compile(r"(^test_.*\.py$|_test\.(py|go|rs|lua|luau)$|[._-](test|spec)\.\w+$|_spec\.\w+$|^conftest\.py$|^tests?\.rs$|Tests?\.(swift|kt|java)$)")
DOC_NAME = re.compile(r"(\.(md|mdx|rst|adoc)$|^(license|changelog|notice|authors)(\.txt)?$)", re.IGNORECASE)
CONFIG_NAME = re.compile(
    r"(\.(json|jsonc|toml|yaml|yml|ini|cfg|conf|env|plist|xml|properties|nix|tf|css|scss)$|\.config\.\w+$|^\.[\w.-]+$"
    r"|^(dockerfile|makefile|justfile|brewfile|gemfile|procfile|requirements[\w-]*\.txt|cmakelists\.txt)$)",
    re.IGNORECASE,
)


def lang_of(path: str) -> str | None:
    return LANGS.get(os.path.splitext(path)[1].lower())


def marker(text: str) -> dict[str, Any]:
    return {"sign": "@", "old": None, "new": None, "text": text}


def header_path(name: str, prefix: str) -> str | None:
    name = name.rstrip("\t")
    if name.startswith('"') and name.endswith('"'):
        try:
            name = json.loads(name)
        except json.JSONDecodeError:
            name = name[1:-1]
    if name == "/dev/null":
        return None
    return name.removeprefix(prefix)


def same_path(header: str) -> str:
    rest = header.removeprefix("diff --git ")
    size = (len(rest) - 5) // 2
    if len(rest) == 2 * size + 5 and rest.startswith("a/") and rest[2 + size :] == " b/" + rest[2 : 2 + size]:
        return rest[2 : 2 + size]
    return rest.split(" b/", 1)[-1]


def finish(path: str, status: str, lines: list[dict[str, Any]], patch: str) -> dict[str, Any]:
    return {
        "path": path,
        "status": status,
        "added": sum(1 for line in lines if line["sign"] == "+"),
        "removed": sum(1 for line in lines if line["sign"] == "-"),
        "digest": hashlib.sha1(patch.encode("utf-8")).hexdigest(),
        "lang": lang_of(path),
        "lines": lines,
    }


def starts_in_comment(texts: list[str], syntax: str) -> bool:
    opener, closer = BLOCK_COMMENT[syntax]
    if syntax != "lua" and texts and (texts[0] == "*" or texts[0].startswith("* ")):
        return True
    for text in texts:
        if opener in text:
            return False
        if syntax == "lua":
            if text in ("]]", "--]]"):
                return True
        elif (text.startswith(closer) or text.endswith(closer)) and '"' not in text:
            return True
    return False


def comment_flags(texts: list[str], syntax: str) -> list[bool]:
    prefix = LINE_COMMENT.get(syntax)
    block = BLOCK_COMMENT.get(syntax)
    inside = block is not None and starts_in_comment(texts, syntax)
    flags: list[bool] = []
    for text in texts:
        comment = False
        if block and inside:
            _, found, rest = text.partition(block[1])
            inside = not found
            comment = not rest.strip()
        elif block and text.startswith(block[0]):
            _, found, rest = text[len(block[0]) :].partition(block[1])
            inside = not found
            comment = not rest.strip()
        elif prefix and text.startswith(prefix):
            comment = not DIRECTIVE.match(text)
        flags.append(comment)
    return flags


def import_flags(texts: list[str], syntax: str) -> list[bool]:
    pattern = IMPORT.get(syntax)
    flags = [False] * len(texts)
    if pattern is None:
        return flags
    closer = ""
    for index, text in enumerate(texts):
        if closer:
            flags[index] = True
            ended = (
                (closer == "js" and JS_IMPORT_END.search(text))
                or (closer == ")" and text.startswith(")"))
                or (closer == ";" and text.endswith(";"))
                or (closer == "\\" and not text.endswith("\\"))
            )
            if ended:
                closer = ""
        elif pattern.match(text):
            flags[index] = True
            if syntax == "js" and text.startswith("import") and not JS_IMPORT_END.search(text):
                closer = "js"
            elif syntax == "py" and "(" in text and ")" not in text:
                closer = ")"
            elif syntax == "py" and text.endswith("\\"):
                closer = "\\"
            elif syntax == "go" and text.endswith("("):
                closer = ")"
            elif syntax == "rust" and not text.endswith(";"):
                closer = ";"
        elif syntax == "js" and JS_IMPORT_CLOSE.match(text):
            flags[index] = True
            before = index - 1
            while before >= 0 and JS_IMPORT_NAME.match(texts[before]):
                flags[before] = True
                before -= 1
    return flags


def fingerprint(texts: list[str], syntax: str) -> list[str]:
    if syntax in TOKEN_SYNTAXES:
        return TOKEN.findall("\n".join(texts))
    if syntax in ("sh", "css"):
        return [text.strip() for text in texts if text.strip()]
    return [text.rstrip() for text in texts if text.strip()]


def weigh_hunk(rows: list[dict[str, Any]], syntax: str) -> tuple[bool, int]:
    weight = 0
    sides: list[list[str]] = []
    whole: list[list[str]] = []
    for sign in "-+":
        side = [row for row in rows if row["sign"] in (" ", sign)]
        texts = [row["text"].strip() for row in side]
        skipped = zip(comment_flags(texts, syntax), import_flags(texts, syntax))
        code = [row for row, text, (comment, imported) in zip(side, texts, skipped) if text and not comment and not imported]
        weight += sum(BRANCH_WEIGHT if BRANCH.search(row["text"]) else 1 for row in code if row["sign"] == sign)
        sides.append(fingerprint([row["text"] for row in code], syntax))
        whole.append(fingerprint([row["text"] for row in side], syntax))
    return whole[0] == whole[1], 0 if sides[0] == sides[1] else weight


def is_generated(path: str, lines: list[dict[str, Any]], marked: bool) -> bool:
    parts = path.split("/")
    name = parts[-1]
    if marked or name in LOCK_NAMES or GENERATED_NAME.search(name) or VENDOR_FOLDERS.intersection(parts[:-1]):
        return True
    if any(line["sign"] == "@" and line["text"] == "Binary file" for line in lines):
        return True
    changed = [len(line["text"]) for line in lines if line["sign"] in "+-"]
    return not DOC_NAME.search(name) and bool(changed) and sum(changed) / len(changed) > LONG_LINE


def kind_of(path: str) -> str:
    parts = path.split("/")
    name = parts[-1]
    if TEST_NAME.search(name) or TEST_FOLDERS.intersection(parts[:-1]):
        return "test"
    if CONFIG_NAME.search(name):
        return "config"
    if DOC_NAME.search(name) or (parts[0] == "docs" and lang_of(path) is None):
        return "docs"
    return "code"


def rank(file: dict[str, Any], marked: bool) -> dict[str, Any]:
    path: str = file["path"]
    lines: list[dict[str, Any]] = file["lines"]
    syntax = SYNTAX.get(os.path.splitext(path)[1].lower(), "")
    starts = [index for index, line in enumerate(lines) if line["sign"] == "@" and HUNK.match(line["text"])]
    hunks: list[dict[str, Any]] = []
    changes = 0.0
    reshaped = bool(starts)
    for start, end in zip(starts, starts[1:] + [len(lines)]):
        blank_only, weight = weigh_hunk([line for line in lines[start + 1 : end] if line["sign"] != "@"], syntax)
        reshaped = reshaped and blank_only
        changes += weight
        if start < MAX_LINES:
            hunks.append({"at": start + 1, "trivial": weight == 0})
    if file["status"] == "D":
        changes *= DELETED_SHARE
    renamed = file["status"] == "R" and not starts
    kind = "generated" if renamed or reshaped or is_generated(path, lines, marked) else kind_of(path)
    if len(lines) > MAX_LINES:
        file["lines"] = lines[:MAX_LINES] + [marker(f"… {len(lines) - MAX_LINES} more lines")]
    return {**file, "kind": kind, "score": round(WEIGHTS[kind] * math.sqrt(changes), 3), "hunks": hunks}


def select(files: list[dict[str, Any]]) -> list[dict[str, Any]]:
    ordered = sorted(files, key=lambda file: (-file["score"], file["path"]))
    total = sum(file["score"] for file in ordered)
    taken = 0.0
    for index, file in enumerate(ordered):
        wanted = index < MIN_IMPORTANT or (index < MAX_IMPORTANT and taken < IMPORTANT_SHARE * total)
        file["important"] = total == 0 or (file["score"] > 0 and wanted)
        taken += file["score"]
    return ordered


def parse_section(section: list[str]) -> dict[str, Any]:
    status = "M"
    old_path: str | None = None
    new_path: str | None = None
    renamed: str | None = None
    lines: list[dict[str, Any]] = []
    old = new = 0
    in_hunk = False
    for raw in section[1:]:
        hunk = HUNK.match(raw)
        if hunk:
            in_hunk = True
            old, new = int(hunk.group(1)), int(hunk.group(2))
            lines.append(marker(raw.expandtabs(TAB)))
        elif not in_hunk:
            if raw.startswith("new file mode"):
                status = "A"
            elif raw.startswith("deleted file mode"):
                status = "D"
            elif raw.startswith("rename to "):
                status = "R"
                renamed = header_path(raw[len("rename to ") :], "")
            elif raw.startswith("--- "):
                old_path = header_path(raw[4:], "a/")
            elif raw.startswith("+++ "):
                new_path = header_path(raw[4:], "b/")
            elif raw.startswith("Binary files "):
                lines.append(marker("Binary file"))
        elif raw.startswith("+"):
            lines.append({"sign": "+", "old": None, "new": new, "text": raw[1:].rstrip("\r").expandtabs(TAB)})
            new += 1
        elif raw.startswith("-"):
            lines.append({"sign": "-", "old": old, "new": None, "text": raw[1:].rstrip("\r").expandtabs(TAB)})
            old += 1
        elif raw.startswith(" ") or raw == "":
            lines.append({"sign": " ", "old": old, "new": new, "text": raw[1:].rstrip("\r").expandtabs(TAB)})
            old += 1
            new += 1
    path = new_path or renamed or old_path or same_path(section[0])
    return finish(path, status, lines, "\n".join(section))


def parse_diff(text: str) -> list[dict[str, Any]]:
    files: list[dict[str, Any]] = []
    section: list[str] = []
    for raw in text.split("\n"):
        if raw.startswith("diff --git "):
            if section:
                files.append(parse_section(section))
            section = [raw]
        elif section:
            section.append(raw)
    if section:
        while len(section) > 1 and section[-1] == "":
            section.pop()
        files.append(parse_section(section))
    return files


def untracked_file(path: str, text: str) -> dict[str, Any]:
    body = text.split("\n")
    if body and body[-1] == "":
        body.pop()
    lines = [marker(f"@@ -0,0 +1,{len(body)} @@")]
    lines.extend(
        {"sign": "+", "old": None, "new": index + 1, "text": row.rstrip("\r").expandtabs(TAB)}
        for index, row in enumerate(body)
    )
    return finish(path, "A", lines, text)


def git(root: str, *args: str, stdin: str | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", root, "-c", "core.quotepath=off", *args],
        input=stdin,
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )


def resolve_base(root: str, wanted: str) -> str | None:
    candidates = [wanted, f"origin/{wanted}"] if wanted else []
    head = git(root, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD")
    if head.returncode == 0 and head.stdout.strip():
        candidates.append(head.stdout.strip())
    candidates.extend(["main", "master"])
    for name in candidates:
        if git(root, "rev-parse", "--verify", "-q", f"{name}^{{commit}}").returncode == 0:
            return name
    return None


def untracked(root: str) -> list[dict[str, Any]]:
    listed = git(root, "ls-files", "--others", "--exclude-standard", "-z")
    if listed.returncode != 0:
        return []
    files: list[dict[str, Any]] = []
    for path in [name for name in listed.stdout.split("\0") if name][:MAX_UNTRACKED_FILES]:
        full = os.path.join(root, path)
        if not os.path.isfile(full) or os.path.getsize(full) > MAX_UNTRACKED_BYTES:
            continue
        with open(full, "rb") as handle:
            data = handle.read()
        if b"\0" in data:
            continue
        files.append(untracked_file(path, data.decode("utf-8", "replace")))
    return files


def marked_generated(root: str, paths: list[str]) -> set[str]:
    checked = git(
        root,
        "check-attr",
        "-z",
        "--stdin",
        "linguist-generated",
        "linguist-vendored",
        stdin="".join(f"{path}\0" for path in paths),
    )
    fields = checked.stdout.split("\0")
    return {path for path, value in zip(fields[::3], fields[2::3]) if value in ("set", "true")}


def review(cwd: str, wanted: str) -> dict[str, Any]:
    top = git(cwd, "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        return {"error": "Not a git repository"}
    root = top.stdout.strip()
    named = git(root, "symbolic-ref", "-q", "--short", "HEAD")
    branch = named.stdout.strip() if named.returncode == 0 else git(root, "rev-parse", "--short", "HEAD").stdout.strip()
    base = resolve_base(root, wanted)
    flags = ["--no-color", "--no-ext-diff", "-M", "-U3"]
    diff = git(root, "diff", "--merge-base", base, *flags) if base else None
    if diff is None or diff.returncode != 0:
        base = "HEAD"
        diff = git(root, "diff", "HEAD", *flags)
    if diff.returncode != 0:
        return {"error": diff.stderr.strip() or "git diff failed"}
    files = parse_diff(diff.stdout) + untracked(root)
    marked = marked_generated(root, [file["path"] for file in files])
    ranked = select([rank(file, file["path"] in marked) for file in files])
    return {"root": root, "branch": branch, "base": base, "files": ranked}


def main() -> int:
    if len(sys.argv) < 2:
        print(json.dumps({"error": "usage: review.py CWD [BASE]"}))
        return 2
    try:
        result = review(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "")
    except FileNotFoundError:
        result = {"error": "git is not installed"}
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
