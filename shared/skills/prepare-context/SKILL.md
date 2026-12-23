---
name: prepare-context
description: Map repo files before planning or editing, or give a brief of changed files, failed checks, and log links.
---

# Prepare context

## Brief

When asked for a brief or handing check evidence to another agent:

1. Get paths with `git status --short --untracked-files=normal`, or `git diff --name-status <range>` if a two- or three-dot range was supplied. Cap either command's output with `| awk 'NR <= 12; END { if (NR > 12) printf "+%d more paths\n", NR - 12 }'`.
2. Include known failures for this repo and revision. Use the check name, exit code, and full-log path from the completed `off` or `proc://` job, or the `local://` spill. For GitHub CI, set `range` to the same diff range or leave it unset for a worktree brief. Query the range's right endpoint, using `HEAD` when omitted:

   ```sh
   set -o pipefail
   range=${range-}
   revision=${range##*..}
   head=$(git rev-parse --verify --end-of-options "${revision:-HEAD}^{commit}") &&
     gh api --paginate "repos/{owner}/{repo}/commits/$head/check-runs?filter=latest" \
       --jq '.check_runs[] | select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "action_required" or .conclusion == "startup_failure") | [.name, .conclusion, (.details_url // .html_url)] | @tsv' |
     awk 'NR <= 5; END { if (NR > 5) printf "+%d more failures\n", NR - 5 }'
   ```

3. Return up to five failures with links and a count of the rest. Label CI findings with the commit they cover. If metadata is absent, say what is unknown. Don't run checks or open logs for a brief.

If a brief is all the user asked for, stop here.

## Map the code

Skip this if the conversation already has the key files and entry points. In omp's main session, when mapping will take ten or more reads of files you won't edit, open a `checkpoint` first and `rewind` with the brief.

1. Scope: user guidance defines it. If unclear, ask for a one-line focus.
2. Entry points: `git diff --name-only` and `git diff --cached --name-only`. With no relevant changes, ask for a file or directory.
3. Expand: `rg --files` in the same directory; `rg -n` for callers, references, imports, exports, and nearby types. Add config, schema, and docs only when they shape the behavior.
4. Prune: drop generated, build, vendored, and unrelated code. Keep tests only when they define or directly cover the behavior, or the user asked.
5. Read targeted sections. Record why each file matters, the domain concepts and boundary it belongs to, and exact types, signatures, and call sites planners will need.

Output a compact brief: scope, files and why each matters, key types, signatures, and symbols, affected callers, and missing neighbors or open questions. End with "Context prepared: N files."
