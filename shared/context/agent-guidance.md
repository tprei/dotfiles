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
| Run tests, builds, and CI, and report the result | `check-runner` | fast and cheap |
| Commit | `git-commit-specialist` | fast and cheap |
| Try to break a change | `enemy`, `reviewer` | strong, and a different model than wrote it where the harness has one |

- Delegate coding that you can brief with paths, interfaces, and a check command, and run slices that share no files in parallel. Do a small edit yourself when writing the brief would take longer than the edit.
- Brief with the goal, the smallest change that meets it, exact paths, decisions already made, and the command that proves it works. Always name subagents.
- `explorer`: one per directory or package, each with an explicit root and one question. Check its `Coverage` section and send another for anything not covered. Then work from the report: open only the lines it cites, to edit them or to check something that looks wrong. When a missed hit is expensive (deletions, renames, migrations, security), run `surveyor` on the same question and take the union.
- `check-runner`: hand it a full check, a build, a CI watch, or several commands in a row, with the directory and the exact commands. It reports exit codes and the first error, and you decide what to do. Run a single quick command yourself.
- UI: `ui-designer` owns presentation and copy across all states. After its report lands, `ui-implementer` or `task` wires data, state, and tests. Send missing states back to the designer.
- An implementer that hits an architectural decision, or fails the same check twice, hands back. Fix the brief or do that part yourself; don't send the same brief to the same tier again, and don't move a running agent to another model.
- Fixes and the next item go to a fresh subagent with the original task, the new instruction, the previous report, and the branch. Resume one only for uncommitted changes, a running process, or a pending question, and never past about 70% context.
- While subagents or background tasks you launched are still running, hold your answer, even when your own work found something. In omp, collect them with `wait`, and call it again if it returns while they're still running, because omp retries an empty reply; elsewhere, end each turn with no text. Write one answer after the last one reports, combining every result. A user message during the wait gets a direct reply.

## Workflow

- Run `prepare-context` first unless you already have the key files. Plans go to `docs/YYYY-MM-DD-<topic>.md`.
- Before you report code done, run the narrowest typecheck, lint, and tests that cover it. If none can run here, name the check you skipped and why.
- After non-trivial changes (multi-file, new logic, auth, migrations, concurrency, IO), run one `enemy` pass on the finished diff.
- Every blocking finding from any reviewer ends as a fix, an issue, or a written reason to leave it. List the ones you didn't fix in your answer.
- New issue: new worktree and branch.
- Dotfile edits: detect platform and shell first, keep edits idempotent and scoped.
- In a repo with `offload.toml`, run every check it declares with `off run <task>` (see the `offload` skill). omp blocks the plain command, except on machines with more memory than the repo's `sprites_up_to_gb`. A lone typecheck, a few test files, or a test that needs this machine's services or files runs here.
- If `off runs-here` exits non-zero (8 GB of memory or less, or up to the repo's `sprites_up_to_gb`), this machine freezes under parallel checks. Run every test, build, lint and typecheck on a Sprite, even a single file: `off run <task>` or `off exec -- '<command>'`. Anything heavy that has to run here, Docker included, goes through `off local -- '<command>'`, which runs one at a time across sessions. Run `orb stop` after using Docker, and close dev servers and browsers when you finish with them.
- Put working clones and worktrees under `~/repos`, never `/tmp`, which a restart wipes. Push work in progress to a branch.

## Git and PRs

- Commit through `git-commit-specialist`. Commit messages are concise and explain why. No agent attribution.
- Let commit and push hooks run on every commit, merge commits included. Never use `--no-verify` or `git commit -n`; if a hook fails, fix the cause or stop and report it. Force-push only with `--force-with-lease`, on a branch you own.
- Merge PRs without asking when the user told you to work independently or to merge them, once CI is green. Otherwise leave merging to the user. Run each merge as its own command, separate from commits and pushes.
- Never discard changes with `git stash`, `git clean`, `git reset --hard`, `git restore`, or `git checkout -- <files>`. Stashes are shared between worktrees. Copy files to `/tmp` before a risky script and copy them back to undo it.
- PR body: at most 40 lines, `##` headings in this order, empty ones dropped: `Why`, `What changed`, `Scope`, `Tradeoffs`, `Blast radius`, `Verification`. Long logs go in a PR comment.

## Output

- Lead with the answer. Use a short paragraph or only the bullets the answer needs. Don't repeat what the screenshot or diff already shows.
- UI work comes with a preview of how it will look: a mockup, SVG, or screenshot.
- Changes go in `diff` blocks, one `# path` header per file; prose only for why.
- `path:line` refs over long code blocks.
- Status reports: done, in progress, and planned, caveats first. Every "verified" names the command and its result.

## Diagrams

The reader looks at the picture first and often at nothing else, so it has to make its point alone.

- When how something works depends on order, branching, who calls whom, or how parts connect, show a diagram first and explain after in a few short lines. If one sentence says it, write the sentence. To compare things, use a table.
- Use the `good-diagrams` skill for every diagram, in replies, PRs, and docs. Never show one its check fails. If the check can't run, say the diagram is unchecked.
- One diagram answers one question. When order matters or a flow loops back, use a sequence diagram. If it still tangles, split it.
- Always: a title that states the point as a sentence, numbered arrows in sequences and maps, a condition on every branch, no crossing lines, and a legend for any dash or color.
- Draw only what the code or the user says. Leave out any arrow you can't trace, and mark proposed parts as proposed.
- In a reply, show it as an image: copy the `<img>` tag the check prints, alone on its own line, never Mermaid source. Use the check's `--text` version only in a client that can't show images. Then add a few lines on what the picture doesn't show.
