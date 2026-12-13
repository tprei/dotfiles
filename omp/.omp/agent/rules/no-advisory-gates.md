---
name: no-advisory-gates
description: "Gates must block: no continue-on-error, allow_failure, || true, or nonzero --max-warnings in CI and task-runner files"
condition:
  - "(?m)continue-on-error:[ \\t]*['\"]?true\\b"
  - "(?m)allow_failure:[ \\t]*['\"]?true\\b"
  - "(?m)\\|\\|[ \\t]*true\\b"
  - "(?m)--max-warnings(?:=|[ \\t]+)[1-9]\\d*\\b"
scope: "tool:edit(**/.github/workflows/*.{yml,yaml}), tool:edit(.gitlab-ci.yml), tool:edit(justfile), tool:edit(Makefile), tool:edit(package.json), tool:edit(lefthook.yml), tool:edit(.pre-commit-config.yaml), tool:write(**/.github/workflows/*.{yml,yaml}), tool:write(.gitlab-ci.yml), tool:write(justfile), tool:write(Makefile), tool:write(package.json), tool:write(lefthook.yml), tool:write(.pre-commit-config.yaml)"
---

A gate was made advisory: `continue-on-error`, `allow_failure`, `|| true`, or a nonzero `--max-warnings`. Gates must block. Fix the failure the gate reports.

For cleanup that may find nothing, use an idempotent form (`rm -f`, `mkdir -p`) instead of `|| true`.
