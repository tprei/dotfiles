---
name: ci-loop
description: Get a pushed branch or PR stack to green CI by fixing failures. Use after pushing, when CI fails, or to babysit CI.
---

# CI loop

1. Target: `gh pr view --json number,headRefName,headRefOid,baseRefName` for the current branch, or the PR given. Graphite stack: `gt log short` and work bottom-up; a parent's failure usually explains its children's.
2. Give the watch to `check-runner`: `gh pr checks <n> --watch --interval 30`. It returns each check's result and the first error per failed job. Only checks on the pushed head count: `headRefOid` must equal `git rev-parse HEAD`.
3. On failure: work from the errors it quotes. When you need more of a log, ask `reader` for it by run ID (`gh run view <id> --log-failed`). Never pull whole logs into your own context. When the quotes don't explain a failure, trace it yourself, inside a `checkpoint` in omp's main session.
4. Classify each failure:
   - Code: the change breaks a test, typecheck, lint, or build.
   - Flaky: unrelated to the diff and passes on rerun.
   - Base: fails on the base branch too (`gh run list --branch <base> --limit 5`).
   - Infra: runner, network, quota, or missing secret.
5. Act:
   - Code: reproduce locally (`off run <task>` when the repo has `offload.toml`), fix the root cause, commit, push.
   - Flaky: `gh run rerun <id> --failed` once; a second failure counts as code until proven otherwise.
   - Base or infra: stop and report it with the evidence.
6. Repeat until every required check is green on the current head. After 5 fix pushes, stop and report what's left.

Rules: never get to green by skipping or disabling tests, adding retries, `continue-on-error`, `|| true`, or loosening thresholds (see `deslop`). Never force-push over commits you didn't write.

Report: PR, head SHA, each failure with its class and fix commit, and the final check state.
