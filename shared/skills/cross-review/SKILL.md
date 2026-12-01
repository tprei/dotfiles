---
name: cross-review
description: Review a branch or PR with `reviewer` and `enemy` in parallel on different models, merge findings tagged by who found them, verify the blocking ones, and keep a patch-id receipt so a rebase doesn't trigger a paid re-review. Expensive; only on explicit request.
---

# Cross review

Two agents review the same diff independently: agreement raises confidence, divergence gets a closer look. Output goes to chat only; never post to GitHub.

1. Target:
   - Current branch: base is the PR's `baseRefName` (`gh pr view --json baseRefName`), else the default branch. `BASE=$(git merge-base origin/<base> HEAD)`, `HEAD_SHA=$(git rev-parse HEAD)`.
   - PR number: `gh pr view <n> --json baseRefName,headRefName,headRefOid`, `git fetch origin <base> <head>`, then `BASE=$(git merge-base origin/<base> origin/<head>)` and `HEAD_SHA=<headRefOid>`.
   - `PATCH_ID=$(git diff "$BASE" "$HEAD_SHA" | git patch-id --stable | cut -d' ' -f1)`.
2. Receipt: `$(git rev-parse --git-common-dir)/cross-review/<branch with / replaced by ->.md`, outside the work tree so it's never committed.
   - Same `PATCH_ID`: report the receipt's result and stop, unless the user forces a rerun.
   - Receipt head is an ancestor of `HEAD_SHA` (`git merge-base --is-ancestor`): review only `<receipt head>..HEAD_SHA`.
   - Otherwise: review `BASE..HEAD_SHA`.
3. Tier: full for 100 or more changed source lines (`git diff --numstat`, excluding tests and generated files), a new cross-cutting module, or migrations, auth, money, or concurrency. Otherwise routine: correctness only.
4. Prior comments: when a PR exists, have `reader` collect its open review comments so the reviewers don't repeat them.
5. Spawn `reviewer` and `enemy` in one `task` batch with the same brief: repo root, `BASE`, `HEAD_SHA`, range, tier, prior comments, read-only, and this output contract:

   ```markdown
   ### [blocking|non-blocking] <title>
   Location: `path:line`
   Problem: <one sentence>
   Failure scenario: <inputs or state -> wrong result>
   Fix: <smallest correct change>
   ```

   Then `## Checked` (what was read and traced, what couldn't be verified); last line exactly `Merge-blocking findings: <n>`. Drop findings that can't be made concrete; no style findings.
6. Merge: dedupe findings that describe the same defect and keep the clearer wording. Verify each blocking finding against the code yourself; drop the ones the code disproves and say why. Tag each `Found by: reviewer | enemy | both`. When the profile maps both agents to the same model (`claude`, `codex`), say so: agreement then means less.
7. Write the receipt: base, head, patch-id, tier, date, blocking count, reviewed range.

## Output

```
## Cross review: <branch or PR> (<tier>, <BASE short>..<HEAD short>)

### [blocking] <title>
Found by: both
Location: `path:line`
Problem: ...
Failure scenario: ...
Fix: ...

## Agreement and divergence
- Both: <titles>
- reviewer only: <titles, with whether each holds>
- enemy only: <titles, with whether each holds>

Merge-blocking findings: <n>
```
