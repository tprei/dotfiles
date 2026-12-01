---
name: resolve-conflicts
description: Resolve git merge, rebase, cherry-pick, or `gt restack`/`gt sync` conflicts, including CI failures caused by conflicts, by understanding both sides and the PR's intent before choosing a resolution.
---

# Resolve conflicts

Understand both sides before resolving. Use after a conflicted `git merge`, `rebase`, `cherry-pick`, `gt restack`, or `gt sync`, or when CI fails from merge conflicts.

1. List: `git status`, `git diff --name-only --diff-filter=U`. Read each conflicted file whole, not only the hunks.
2. Feature side, what and why: `gh pr view --json number,title,body,baseRefName,headRefName,comments,reviews` (review requests often explain the current state) and the full branch diff against its base, not only the conflicted files.
3. Base side, what and why: `git log --oneline HEAD...MERGE_HEAD -- <files>` (rebase: `git log --oneline ORIG_HEAD...REBASE_HEAD -- <files>`), `git show` on the relevant base commits, and their PRs (`gh pr list --search <sha> --state merged`).
4. Context: `rg` usages of the functions and types involved, nearby files that import them, and the tests that cover them.
5. Decide per file. Resolve clear cases directly:
   - Rename or refactor vs functional change: apply the functional change on the new names and structure.
   - New code vs modified code: keep both, adapted to work together.
   - Deletion vs modification: delete if the reason for deleting still holds, else keep the modification.

   Ask when both sides change the same logic functionally, intents contradict, it's a design decision (different API shapes), or confidence is low. Give each side's intent with commit refs, why they conflict, your best guess, and what's uncertain.
6. Per file: write the merged code, remove every marker, check `git diff --check`, then `git add <file>`.
7. Verify: typecheck or build, the affected tests, and a whole-file reread of each resolution. On failure, investigate and adjust.

Rules: never take ours or theirs without understanding both; never resolve what you don't understand; two intentional sides usually means combine, not choose; watch imports and signatures changed on either side; regenerate generated files (lockfiles, codegen) instead of hand-merging; no TODOs or partial merges.

Report per file: base change, feature change, and resolution, each with what and why; then verification (no markers left, build and tests pass).
