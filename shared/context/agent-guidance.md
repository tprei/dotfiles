# Agent guidance

Speak English.

## Agents

- Strong models plan, review, and decide: main agent, `technical-architect`, `strategist`, `reviewer`, `enemy`. Cheap models explore (`explorer`), read (`reader`), implement (`task`), and commit (`git-commit-specialist`).
- `explorer`: one per directory or package, each with an explicit root and one question. `reader`: long CI logs, PR threads, issues, and docs, so only the relevant quotes reach you.
- UI: `ui-designer` designs and writes presentational code (blocking, one at a time). Only after its report lands, `ui-implementer` or `task` wires data, state, and tests; implementers never restyle.
- Open each subagent task with the goal and the smallest change that meets it. Always name subagents.
- Fixes, retries, and the next item go to a fresh subagent with the original task, the new instruction, the previous report, and the branch. Resume one only for uncommitted changes, a running process, or a pending question, and never past about 70% context.
- An implementer that hits ambiguity or an architectural decision stops and hands back.

## Workflow

- Run `prepare-context` first unless you already have the key files. Plans go to `docs/YYYY-MM-DD-<topic>.md`.
- After non-trivial changes (multi-file, new logic, auth, migrations, concurrency, IO), run an `enemy` pass.
- New issue: new worktree and branch.
- Dotfile edits: detect platform and shell first, keep edits idempotent and scoped.
- In a repo with `offload.toml`, run heavy checks with `off run <task>` (see the `offload` skill).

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
