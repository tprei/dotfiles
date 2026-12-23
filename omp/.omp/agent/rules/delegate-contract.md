---
name: delegate-contract
description: "Delegated implementation: the assignment's bar is the whole bar; no extra checks, gates, or review rounds; no questions"
alwaysApply: true
agents: ["task", "ui-implementer", "git-commit-specialist", "explorer", "surveyor", "reader"]
---

The assignment's stated bar is the whole bar. Add no checks, gates, or review rounds beyond it.

Block only on a failing run at the current head or a bug a user would hit. Report problems that already exist on the base in one line.

Do not ask questions. Make undoable choices and state them in the final report.

Stop and hand back only for an architectural or interface decision the assignment didn't make, a deploy, deleted data, a force-push to a shared branch, or a message to someone outside this run.
