---
name: commit-scope
description: Isolate and commit a safe logical change, staging only in-scope files. Use to commit current work or split commit scope.
---

# Commit scope

Give `git-commit-specialist` the scope the user named and what this session changed. It reads the diff, so don't read it first yourself. Relay its commit hashes and what it left uncommitted.

Without that agent, do it directly:

1. Read `git status --short` and `git diff HEAD`.
2. Stage only in-scope changes, by hunk when a file mixes two.
3. Commit with a subject that says what changed and a short body that says why.
4. If in-scope work can't be separated safely, commit nothing and say what blocks it.
