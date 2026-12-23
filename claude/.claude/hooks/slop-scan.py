#!/usr/bin/env python3
"""PostToolUse hook: run slop-scan on the file Claude just edited and hand the findings back.

Exit 2 shows stderr to Claude, in the main session and in subagents. A scan that can't run exits 1,
which tells the user without interrupting Claude.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
from pathlib import Path

SCAN_TIMEOUT = 25
SOURCE_SUFFIXES = {".ts", ".mts", ".cts", ".tsx", ".js", ".mjs", ".cjs", ".jsx"}


def main() -> int:
    path = Path(json.load(sys.stdin)["tool_input"]["file_path"])
    if path.suffix not in SOURCE_SUFFIXES or not path.is_file():
        return 0
    scanner = shutil.which("slop-scan") or str(Path.home() / ".local/bin/slop-scan")
    try:
        scan = subprocess.run(
            [scanner, "--report-style=short", str(path)],
            capture_output=True,
            text=True,
            timeout=SCAN_TIMEOUT,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"slop-scan did not run: {error}", file=sys.stderr)
        return 1
    if scan.returncode == 0:
        return 0
    if not scan.stdout.strip():
        print(f"slop-scan failed: {scan.stderr.strip()}", file=sys.stderr)
        return 1
    print(f"slop-scan found issues in the file you just edited. Fix each one at its root:\n{scan.stdout.strip()}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
