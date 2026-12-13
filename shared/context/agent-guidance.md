# Agent guidance

Speak English.

## Agents

- Strong models plan, review, and decide: main agent, `technical-architect`, `strategist`, `reviewer`, `enemy`. Cheap models explore (`explorer`), read (`reader`), implement (`task`), and commit (`git-commit-specialist`).
- `explorer`: one per directory or package, each with an explicit root and one question. `reader`: long CI logs, PR threads, issues, and docs, so only the relevant quotes reach you.
- UI: `ui-designer` designs and writes presentational code (blocking, one at a time). Only after its report lands, `ui-implementer` or `task` wires data, state, and tests; implementers never restyle.
- Open each subagent task with the goal and the smallest change that meets it. Always name subagents.
- Fixes, retries, and the next item go to a fresh subagent with the original task, the new instruction, the previous report, and the branch. Resume one only for uncommitted changes, a running process, or a pending question, and never past about 70% context.
- An implementer that hits ambiguity or an architectural decision stops and hands back.
- Unexpected changes in the repo may belong to the user or another agent. Leave them alone and work around them.

## Planning

- Run `prepare-context` first unless you already have the key files.
- Plans go to `docs/YYYY-MM-DD-<topic>.md` and are specs a small model executes without choosing architecture, interfaces, or file placement: exact paths to add, edit, and delete; full types and signatures; step-by-step changes with snippets; every call site and re-export; error handling and edge cases; verification commands with expected results; non-goals. Sequence them into small, testable steps.

## Engineering

- Design around the domain: bounded contexts with explicit boundaries, domain language in names, domain rules in the domain layer.
- Explicit code and types, no nested ternaries, the repo's existing conventions, nothing speculative.
- One approach. No "try X, fall back to Y". Find the root cause; if you can't, say so.
- After two failed fixes that share an assumption, test that assumption directly before writing a third.
- Use official docs and primary sources.
- After non-trivial changes (multi-file, new logic, auth, migrations, concurrency, IO), run an `enemy` pass.
- New issue: new worktree and branch.
- Dotfile edits: detect platform and shell first, keep edits idempotent and scoped.
- In a repo with `offload.toml`, run heavy checks with `off run <task>` (see the `offload` skill).

## Code hygiene

- NEVER add code comments unless the user asks for them.
- No unjustified `cast()`/`Any`, no broad catches that swallow errors, no silencing excludes or baseline files. Lint and typecheck pass with zero warnings.
- Runtime guards (`typeof`, `?.`, `?? default`) only where data crosses a wire or process edge, through the existing decoder.
- No dead code, debug prints, unused imports, or untracked `TODO`s.
- Prefer `rg`, `fd`, and non-interactive commands.

## Git and PRs

- After significant changes, use `git-commit-specialist`. Commit messages are concise and explain why. No agent attribution.
- PR body: at most 40 lines, `##` headings in this order, empty ones dropped: `Why`, `What changed`, `Scope`, `Tradeoffs`, `Blast radius`, `Verification`. Long logs go in a PR comment.

## Output

- Lead with the answer, about one screenful, 3 to 6 single-line bullets or one short paragraph.
- Explanations lead with a diagram (mermaid, or ASCII at most 76 columns), then a few short lines. Labels are 1 to 3 words or a real symbol name; label every branch.
- UI work comes with a preview of how it will look: a mockup, SVG, or screenshot.
- Changes go in `diff` blocks, one `# path` header per file; prose only for why.
- `path:line` refs over long code blocks.
- Status reports: done, in progress, and planned, caveats first. Every "verified" names the command and its result.
