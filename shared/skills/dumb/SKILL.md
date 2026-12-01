---
name: dumb
description: Explain the full issue from the current thread in concise, friendly, plain language with concrete pointers. Use when the user invokes `$dumb`, asks for an end-to-end explanation, wants the thread simplified, or doesn't want a wall of text.
---

# Dumb

Compact whole-thread explanation.

- Review everything: tool results, decisions, corrections, open questions.
- Keep only the causal chain (trigger, behavior, cause, who or what is affected, current state); skip repeated investigation, dead ends, and irrelevant chronology.
- Define unfamiliar terms in a few words; friendly and direct, not patronizing.
- Put a pointer beside each claim: exact `path:line`, symbols, PRs, issues, logs, commands, or doc links from the thread.
- Mark confirmed vs likely vs unknown; never invent links. No new investigation or changes unless asked.

Shape, when the context supports it: `**Short version:**` in 1 to 2 sentences, then bullets `**Start:**` trigger or input, `**Break:**` unexpected behavior and impact, `**Why:**` root cause or best-supported explanation, `**Now:**` current state, unknowns, or next decision; each ends with ` — <pointer>`.

Under 180 words and six bullets; omit empty labels, merge overlaps, go shorter when it's simple. No preamble, conclusion, table, or evidence dump.
