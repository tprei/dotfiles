---
name: herdr
description: "Control Herdr (terminal multiplexer for coding agents): panes, tabs, workspaces, commands, or another agent. Use only when the user explicitly mentions Herdr, not merely for background, delegated, or parallel work. Requires HERDR_ENV=1."
---

# Herdr

Herdr organizes terminals into workspaces, tabs, and panes, recognizes coding agents in panes, and exposes the current session through the `herdr` CLI.

## References

- `references/agents.md`: lifecycle states, `agent prompt`/`wait` semantics, and error codes. Read before prompting or waiting on an agent.
- `references/output.md`: `wait-output` matching, read sources, `--format ansi`, and recovering alternate-screen output. Read when a read or wait doesn't show what you expect.
- `references/machines.md`: IDs after `pane move`, server-scoped IDs, and SSH machine profiles. Read when moving panes, targeting another machine, or running `herdr machine`.

## Preflight and discovery

- First run `test "${HERDR_ENV:-}" = 1`. If it fails, say you're not inside Herdr and stop; never inspect or control the focused session from outside. When it passes, `herdr` in `PATH` talks to the current session.
- The installed binary is the syntax authority: `herdr --help`, then a group without a subcommand (`herdr agent`, `pane`, `workspace`, `tab`, `worktree`, `terminal`, `notification`, `integration`, `session`, `machine`).
- Never run bare `herdr` (launches or attaches the TUI). Never probe mutating nested commands by omitting args; `herdr workspace create` runs with defaults.
- Most commands return JSON; read IDs and state from responses instead of predicting them.

## Panes, agents, and targets

- Pane commands control raw terminals, shells, tests, servers, input, and output. Agent commands control the recognized coding agent in a pane and interpret lifecycle states; use them when Herdr must validate agent identity.
- `agent start` needs an existing available shell pane (at its prompt, shell in the foreground, no command, editor, or agent running) and never creates, splits, or moves layout.
- Agent targets: a unique live name matching `[a-z][a-z0-9_-]{0,31}`, or the hosting pane ID; not terminal IDs or agent-kind labels. A name follows the pane occupant and clears when it exits, is released, or is replaced.
- IDs are opaque: workspace `w1`, tab `w1:t1`, pane `w1:p1`; closed IDs aren't reused. Caller context: `$HERDR_WORKSPACE_ID`, `$HERDR_TAB_ID`, `$HERDR_PANE_ID`.
- Prefer `--current` for the calling pane; omitting a target may hit the UI-focused pane of the user or another client.
- Discover: `herdr workspace list`, `herdr tab list --workspace "$HERDR_WORKSPACE_ID"`, `herdr pane current --current`, `herdr pane list --workspace "$HERDR_WORKSPACE_ID"`, `herdr agent list`.
- Creation results: `workspace create` gives `.result.workspace`, `.result.tab`, `.result.root_pane`; `tab create` gives `.result.tab`, `.result.root_pane`; `pane split` gives `.result.pane`.

## Create a sibling pane

- Default to a sibling in the current tab and cwd; create a workspace, tab, worktree, or other cwd only when the user explicitly asks.
- Honor a requested direction; otherwise check `herdr pane layout --pane "$HERDR_PANE_ID"`: wide splits `right`, narrow or tall splits `down`, and avoid repeated same-direction splits that leave unusably narrow columns or short rows.
- `herdr pane split --current --direction right --cwd "$PWD" --no-focus`, then read `.result.pane.pane_id`.

## Start and prompt an agent

```bash
herdr agent start reviewer --kind codex --pane <returned-pane-id>
herdr agent start reviewer --kind codex --pane <returned-pane-id> -- <agent-args...>
herdr agent prompt reviewer "Review the current diff and report only actionable findings." --wait --timeout 120000
herdr agent send-keys reviewer esc
herdr agent get reviewer
herdr agent read reviewer --source recent-unwrapped --lines 120
```

- Use the user-requested kind and a useful unique name; `herdr agent` lists kinds and options; native agent args go only after `--`.
- `--wait` alone covers normal work; use `--until` only for state-specific waits (`herdr agent wait reviewer --until blocked --timeout 120000`).
- If a prompt returns `agent_blocked` or a wait returns `blocked`, inspect `agent get`/`agent read` and ask the user before answering the dialog. A timeout or stall doesn't prove non-delivery; never blindly resubmit.
- Use the pane surface for an agent only for intentional raw terminal control.

## Run an ordinary command

```bash
herdr pane run <returned-pane-id> "just test"
herdr pane wait-output <returned-pane-id> --match "test result" --timeout 120000
herdr pane read <returned-pane-id> --source recent-unwrapped --lines 120
```

`pane run` sends text and Enter atomically. Omitting `--timeout` waits indefinitely.

## Safety rules

- Use `--no-focus` for background work unless the user asked to switch context. Target with `--current`, an explicit pane ID, or a unique agent name; never another client's focused pane. Never derive IDs from sidebar order or examples.
- Don't close workspaces, tabs, panes, or sessions you didn't create unless the user explicitly asks. `workspace close --group` closes the primary workspace and its linked worktree workspaces; never add it merely to bypass `workspace_group_close_required`.
- Use `--trust-repository` only after the user verified the repo; it grants per-request Git trust and isn't a routine retry for a failed worktree command.
- Client and server versions can differ after an update; check `herdr status` before relying on new server features. A missing method isn't permission to stop or upgrade a server.
- Never run `herdr server stop` from an active session unless the user explicitly intends to stop the server and its pane processes. Never kill the main Herdr process; use named test sessions for isolated experiments.
- CLI server errors are JSON on stderr with exit 1; syntax errors exit 2.
