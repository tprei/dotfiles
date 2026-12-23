---
name: engineering
description: "Engineering, planning, and code hygiene rules for every agent"
alwaysApply: true
---

## Planning

Plans are specs a mid-tier model executes without choosing architecture, interfaces, or file placement: exact paths to add, edit, and delete; full types and signatures; step-by-step changes with snippets; every call site and re-export; error handling and edge cases; verification commands with expected results; non-goals. Sequence them into small, testable steps.

## Engineering

- Design around the domain: bounded contexts with explicit boundaries, domain language in names, domain rules in the domain layer.
- Explicit code and types, no nested ternaries, the repo's existing conventions, nothing speculative.
- One approach. No "try X, fall back to Y", no compatibility shims. Find the root cause; if you can't, say so.
- After two failed fixes that share an assumption, test that assumption directly before writing a third.
- Use official docs and primary sources.
- Unexpected changes in the repo may belong to the user or another agent. Leave them alone and work around them.

## Context

- Explore through a subagent when the question can be briefed in a few lines or splits into parallel parts.
- Use `checkpoint` before a main-agent detour that depends on what this session already learned and needs many reads; `rewind` with the findings when it ends.
- One to three quick reads need neither.
- Fix every finding the post-edit lint reports in files you edit, including old ones.

## Code hygiene

- Don't add code comments unless the user asks for them.
- No `as any` without sign-off, no unjustified `cast()`/`Any`, and no broad catches that swallow errors. Don't silence checks through excludes or baselines. Lint and typecheck pass with zero warnings; run them on what you changed before you report it done, or name the check that couldn't run.
- Runtime guards (`typeof`, `?.`, `?? default`) only where data crosses a wire or process edge, through the existing decoder.
- No dead code, debug prints, unused imports, or untracked `TODO`s.
- Prefer `rg`, `fd`, and non-interactive commands.
- Edit source with `edit`, `ast_edit` for codemods, or `lsp` rename for symbols; never edit source from shell, including heredocs and redirects.
- A test's expected value is a literal or comes from an independent source, never from the code under test.
- A test whose assertions can all be skipped (behind an `if`, inside a `catch`, or absent) is a failing test.
- Code that validates with a decoder uses the decoded value afterwards, never the raw input.
- Decode data from outside with the repo's schema validator (zod, valibot, pydantic). Never hand-roll `isRecord` or `typeof x === "object"` shape checks.
