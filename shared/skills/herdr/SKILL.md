---
name: herdr
description: "Control Herdr (terminal multiplexer for coding agents): panes, tabs, workspaces, commands, or another agent. Use only when the user explicitly mentions Herdr, not merely for background, delegated, or parallel work. Requires HERDR_ENV=1."
---

# Herdr

1. Run `test "${HERDR_ENV:-}" = 1`. If it fails, say you're not inside Herdr and stop; never inspect or control the focused session from outside.
2. Run `herdr --skill` and follow it. It is Herdr's own guide for agents, printed by the installed version, so it is always current. Read all of it before you control anything: it holds the safety rules.
3. For a command's exact arguments, run `herdr COMMAND --help`.

For the user's own keys, config and the desktop app, use the `herdr-specialist` skill.
