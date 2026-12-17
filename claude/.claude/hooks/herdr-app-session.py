#!/usr/bin/env python3
"""SessionStart hook: label the Herdr app terminal with the Claude or Codex session it runs.

On every SessionStart inside a Herdr app terminal, with HC_TERMINAL_ID set and `hc` on PATH, it runs
`hc label <terminal> <agent>.session=<session_id> <agent>.transcript=<transcript_path>` so app mods
find the session. The agent is `claude` by default and `codex` with `--agent codex`. Subagent sessions
are skipped: Claude marks them with agent_id in the hook input, Codex in its rollout's first line.
It prints nothing and exits 0 in every case.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys

HC_TIMEOUT = 5
AGENTS = ("claude", "codex")


def codex_subagent(transcript: str) -> bool:
    try:
        with open(transcript, "rb") as handle:
            first = json.loads(handle.readline())
    except (OSError, ValueError):
        return False
    meta = first.get("payload") if isinstance(first, dict) else None
    if not isinstance(meta, dict):
        return False
    source = meta.get("source")
    return meta.get("thread_source") == "subagent" or (isinstance(source, dict) and "subagent" in source)


def labels(event, agent: str = "claude") -> list[str] | None:
    if not isinstance(event, dict) or event.get("agent_id"):
        return None
    session, transcript = event.get("session_id"), event.get("transcript_path")
    if not (isinstance(session, str) and session and isinstance(transcript, str) and transcript):
        return None
    if agent == "codex" and codex_subagent(transcript):
        return None
    return ["%s.session=%s" % (agent, session), "%s.transcript=%s" % (agent, transcript)]


def agent_from(argv: list[str]) -> str:
    if len(argv) >= 2 and argv[0] == "--agent" and argv[1] in AGENTS:
        return argv[1]
    return "claude"


def main(argv: list[str] | None = None) -> int:
    agent = agent_from(sys.argv[1:] if argv is None else argv)
    terminal = os.environ.get("HC_TERMINAL_ID")
    hc = shutil.which("hc")
    if not terminal or not hc:
        return 0
    try:
        pairs = labels(json.load(sys.stdin), agent)
    except ValueError:
        return 0
    if not pairs:
        return 0
    try:
        subprocess.run([hc, "label", terminal, *pairs], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=HC_TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
