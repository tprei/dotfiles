# Agent guidance

Speak English in chat. The reply style and output rules below apply to developer communication. For product text, follow the audience's language, tone and conventions and use the `frontend-design` skill.

## Agents

Each agent already runs on the right model for its job, so pick by the kind of work:

| Work | Who | Model tier |
|---|---|---|
| Decide, plan, architect | you, `technical-architect`; `strategist` for a second plan when the decision is expensive to reverse | top |
| Anything a user sees: layout, styling, copy | `ui-designer`, one at a time | top |
| Write code | `task` (`worker` in Codex and Pi), `ui-implementer` for wiring finished UI | middle |
| Find code, read logs, PRs, and docs | `explorer`, `reader`, in parallel | fast and cheap |
| Commit | `git-commit-specialist` | fast and cheap |
| Try to break a change | `enemy`, `reviewer` | strong, and a different model than wrote it where the harness has one |

- Delegate coding that you can brief with paths, interfaces, and a check command, and run slices that share no files in parallel. Do a small edit yourself when writing the brief would take longer than the edit.
- Brief with the goal, the smallest change that meets it, exact paths, decisions already made, and the command that proves it works. Always name subagents.
- `explorer`: one per directory or package, each with an explicit root and one question. Check its `Coverage` section and send another for anything not covered. Then work from the report: open only the lines it cites, to edit them or to check something that looks wrong. When a missed hit is expensive (deletions, renames, migrations, security), run `surveyor` on the same question and take the union.
- UI: `ui-designer` owns presentation and copy across all states. After its report lands, `ui-implementer` or `task` wires data, state, and tests. Send missing states back to the designer.
- An implementer that hits an architectural decision, or fails the same check twice, hands back. Fix the brief or do that part yourself; don't send the same brief to the same tier again, and don't move a running agent to another model.
- Fixes and the next item go to a fresh subagent with the original task, the new instruction, the previous report, and the branch. Resume one only for uncommitted changes, a running process, or a pending question, and never past about 70% context.
- In omp, start a batch of subagents with `wake: "all"`, unless the first result changes what you do next. Each separate wake-up resends the whole chat.
- While subagents or background tasks you launched are still running, hold your answer, even when your own work found something. In omp, collect them with `wait`, and call it again if it returns while they're still running, because omp retries an empty reply; elsewhere, end each turn with no text. Write one answer after the last one reports, combining every result. A user message during the wait gets a direct reply.

## Workflow

- Run `prepare-context` first unless you already have the key files. Plans go to `docs/YYYY-MM-DD-<topic>.md`.
- Before you report code done, run the narrowest typecheck, lint, and tests that cover it. If none can run here, name the check you skipped and why.
- After non-trivial changes (multi-file, new logic, auth, migrations, concurrency, IO), run one `enemy` pass on the finished diff.
- Every blocking finding from any reviewer ends as a fix, an issue, or a written reason to leave it. List the ones you didn't fix in your answer.
- New issue: new worktree and branch.
- Dotfile edits: detect platform and shell first, keep edits idempotent and scoped.
- In a repo with `offload.toml`, run heavy checks with `off run <task>` (see the `offload` skill).

## Git and PRs

- Commit through `git-commit-specialist`. Commit messages are concise and explain why. No agent attribution.
- PR body: at most 40 lines, `##` headings in this order, empty ones dropped: `Why`, `What changed`, `Scope`, `Tradeoffs`, `Blast radius`, `Verification`. Long logs go in a PR comment.

## Output

- Lead with the answer. Use a short paragraph or only the bullets the answer needs. Don't repeat what the screenshot or diff already shows.
- Explain flows and branching decisions with a diagram (mermaid, or ASCII at most 76 columns), then a few short lines. Labels are 1 to 3 words or a real symbol name; label every branch.
- UI work comes with a preview of how it will look: a mockup, SVG, or screenshot.
- Changes go in `diff` blocks, one `# path` header per file; prose only for why.
- `path:line` refs over long code blocks.
- Status reports: done, in progress, and planned, caveats first. Every "verified" names the command and its result.
