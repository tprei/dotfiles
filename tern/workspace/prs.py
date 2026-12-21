#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import subprocess
import sys
from typing import Any

FAILED = {"FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR"}
PASSED = {"SUCCESS", "NEUTRAL", "SKIPPED"}
REVIEWS = {"APPROVED": "approved", "CHANGES_REQUESTED": "changes", "REVIEW_REQUIRED": "pending"}
FIELDS = (
    "number,title,url,headRefName,baseRefName,isDraft,reviewDecision,headRefOid,statusCheckRollup,isCrossRepository"
)


def git_output(cwd: str, *args: str) -> str | None:
    done = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True, check=False)
    if done.returncode != 0:
        return None
    return done.stdout.strip()


def local_heads(root: str) -> dict[str, str]:
    output = git_output(root, "for-each-ref", "--format=%(refname:short) %(objectname)", "refs/heads")
    if output is None:
        return {}
    heads: dict[str, str] = {}
    for line in output.splitlines():
        name, sha = line.split(" ")
        heads[name] = sha
    return heads


def ahead(root: str, branch: str, remote_sha: str) -> bool:
    for upstream in (remote_sha, f"refs/remotes/origin/{branch}"):
        count = git_output(root, "rev-list", "--count", f"{upstream}..refs/heads/{branch}")
        if count is not None:
            return count != "0"
    return False


def pushed_heads(root: str, listed: list[dict[str, Any]], local: dict[str, str]) -> dict[str, str]:
    heads = dict(local)
    for pr in listed:
        name, remote_sha = pr["headRefName"], pr["headRefOid"]
        sha = heads.get(name)
        if sha is not None and sha != remote_sha and not ahead(root, name, remote_sha):
            heads[name] = remote_sha
    return heads


def check_state(check: dict[str, Any]) -> str:
    if check.get("__typename") == "StatusContext":
        state = (check.get("state") or "").upper()
        if state in FAILED:
            return "fail"
        if state in PASSED:
            return "pass"
        return "running"
    if (check.get("status") or "").upper() != "COMPLETED":
        return "running"
    conclusion = (check.get("conclusion") or "").upper()
    if conclusion in FAILED:
        return "fail"
    if conclusion in PASSED:
        return "pass"
    return "skipped"


def check_entry(check: dict[str, Any]) -> dict[str, Any]:
    return {
        "name": check.get("name") or check.get("context") or "",
        "state": check_state(check),
        "url": check.get("detailsUrl") or check.get("targetUrl") or None,
    }


def worst(states: list[str]) -> str:
    for state in ("fail", "running", "pass"):
        if state in states:
            return state
    return "none"


def review_state(decision: str | None) -> str:
    return REVIEWS.get(decision or "", "none")


def pr_entry(pr: dict[str, Any], local: dict[str, str], branch: str | None) -> dict[str, Any]:
    checks = [check_entry(check) for check in pr["statusCheckRollup"] or []]
    states = [check["state"] for check in checks]
    counted = [state for state in states if state != "skipped"]
    head = pr["headRefName"]
    local_sha = local.get(head)
    return {
        "number": pr["number"],
        "title": pr["title"],
        "url": pr["url"],
        "branch": head,
        "base": pr["baseRefName"],
        "state": "draft" if pr["isDraft"] else "open",
        "review": review_state(pr["reviewDecision"]),
        "ci": worst(states),
        "failed": counted.count("fail"),
        "passed": counted.count("pass"),
        "total": len(counted),
        "unpushed": local_sha is not None and local_sha != pr["headRefOid"],
        "current": head == branch,
        "checks": checks,
    }


def build_stack(listed: list[dict[str, Any]], branch: str | None) -> list[dict[str, Any]] | None:
    prs = [pr for pr in listed if not pr.get("isCrossRepository") and pr["headRefName"] != pr["baseRefName"]]
    head = next((pr for pr in prs if pr["headRefName"] == branch), None)
    if head is None:
        return None
    root = head
    seen = {head["number"]}
    while True:
        below = next(
            (pr for pr in prs if pr["number"] not in seen and pr["headRefName"] == root["baseRefName"]),
            None,
        )
        if below is None:
            break
        seen.add(below["number"])
        root = below
    ordered: list[dict[str, Any]] = []
    visited: set[int] = set()

    def visit(pr: dict[str, Any]) -> None:
        visited.add(pr["number"])
        ordered.append(pr)
        children = sorted(
            (child for child in prs if child["number"] not in visited and child["baseRefName"] == pr["headRefName"]),
            key=lambda child: child["number"],
        )
        for child in children:
            if child["number"] not in visited:
                visit(child)

    visit(root)
    return ordered


def stack_for(prs: list[dict[str, Any]], local: dict[str, str], branch: str | None) -> dict[str, Any] | None:
    chain = build_stack(prs, branch)
    if chain is None:
        return None
    entries = [pr_entry(pr, local, branch) for pr in chain]
    label = f"#{entries[0]['number']}" if len(entries) == 1 else f"{len(entries)} PRs"
    return {"prs": entries, "ci": worst([entry["ci"] for entry in entries]), "label": label}


def list_prs(root: str) -> list[dict[str, Any]] | None:
    try:
        done = subprocess.run(
            ["gh", "pr", "list", "--state", "open", "--limit", "100", "--json", FIELDS],
            cwd=root,
            env={**os.environ, "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"},
            timeout=25,
            capture_output=True,
            text=True,
            check=False,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return None
    if done.returncode != 0:
        return None
    return json.loads(done.stdout)


def stacks_for(cwds: list[str]) -> dict[str, dict[str, Any] | None]:
    stacks: dict[str, dict[str, Any] | None] = {}
    repos: dict[str, tuple[list[dict[str, Any]], dict[str, str]] | None] = {}
    for cwd in cwds:
        root = git_output(cwd, "rev-parse", "--show-toplevel")
        if root is None:
            stacks[cwd] = None
            continue
        if root not in repos:
            found = list_prs(root)
            repos[root] = None if found is None else (found, pushed_heads(root, found, local_heads(root)))
        repo = repos[root]
        if repo is None:
            stacks[cwd] = None
            continue
        listed, local = repo
        stacks[cwd] = stack_for(listed, local, git_output(cwd, "symbolic-ref", "--quiet", "--short", "HEAD"))
    return stacks


def main() -> int:
    cwds = sys.argv[1:] or json.load(sys.stdin)["cwds"]
    print(json.dumps({"stacks": stacks_for(cwds)}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
