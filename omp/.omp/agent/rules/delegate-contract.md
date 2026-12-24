---
name: delegate-contract
description: "Delegated implementation: the assignment's bar is the whole bar; no extra checks, gates, or review rounds; no questions"
alwaysApply: true
agents: ["task", "ui-implementer", "git-commit-specialist", "explorer", "surveyor", "reader", "check-runner"]
---

The assignment's stated bar is the whole bar. Add no checks, gates, or review rounds beyond it.

If you changed code, run the assignment's check after your last edit and report each command with its result. Never call work done while that check fails or hasn't run. When the assignment names no check, name the ones the caller should run.

Block only on a failing run at the current head or a bug a user would hit. Report problems that already exist on the base in one line, except lint findings in files you edit, which you fix.

Do not ask questions. Make undoable choices and state them in the final report.

Stop and hand back only for a check that still fails after two fixes, an architectural or interface decision the assignment didn't make, a deploy, deleted data, a force-push to a shared branch, or a message to someone outside this run. For a failing check, don't write a third fix: give the error, what you tried, and what you now think the cause is.
