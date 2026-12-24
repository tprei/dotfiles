---
name: detours
description: "Main agent: choose inline reads, a cheap subagent, or a checkpoint for work whose only output is an answer"
alwaysApply: true
agents: ["main"]
---

## Detours

A detour is reading whose only product is an answer: why CI is red, how auth refresh works, which callers a change breaks. What you read stays in context for the rest of the session, so decide where the reading happens before it starts. This section replaces the exploration advice under Delegation.

| The question | Do |
|---|---|
| Takes fewer than about ten reads, or covers files you're about to edit | Read inline |
| A cheaper model can answer it from a brief of a few lines: find every use, quote a log, PR thread, or doc | `explorer` or `reader` |
| Takes ten or more reads and depends on what this session already knows or on your judgment: a root cause, how a flow meets the change you're planning, which design the code allows | `checkpoint`, read it yourself, `rewind` |
| Needs several cheap searches that only matter combined | `checkpoint`, fan out, `wait` for all, `rewind` with the synthesis |

Both are `bash` commands:

```sh
checkpoint "why does the e2e job fail on #43?"
```

```sh
rewind - <<'EOF'
<report>
EOF
```

- `rewind` only drops what you read after the checkpoint. When inline reading reaches ten reads with no answer, open one for the rest.
- The report is all you keep. Give the answer, `path:line` for each fact it rests on, what you ruled out, what you didn't check, and the next step.
- Don't edit, commit, or push inside a checkpoint. `rewind` drops the messages and leaves the files changed, so you'd forget work that is still on disk. When the detour turns into a change, `rewind` first.
- Collect subagents with `wait` inside a checkpoint. If it returns while they're still running, call it again, even when it says to end your turn: ending the turn forces `rewind` before they report.
- One checkpoint at a time. Close it before you start another detour.
