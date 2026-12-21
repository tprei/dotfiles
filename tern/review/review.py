#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import json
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
    added = sum(1 for line in lines if line["sign"] == "+")
    removed = sum(1 for line in lines if line["sign"] == "-")
    if len(lines) > MAX_LINES:
        rest = len(lines) - MAX_LINES
        lines = lines[:MAX_LINES] + [marker(f"… {rest} more lines")]
    return {
        "path": path,
        "status": status,
        "added": added,
        "removed": removed,
        "digest": hashlib.sha1(patch.encode("utf-8")).hexdigest(),
        "lang": lang_of(path),
        "lines": lines,
        "hunks": [index + 1 for index, line in enumerate(lines) if line["sign"] == "@" and HUNK.match(line["text"])],
    }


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


def git(root: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", root, "-c", "core.quotepath=off", *args],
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
    return {"root": root, "branch": branch, "base": base, "files": parse_diff(diff.stdout) + untracked(root)}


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
