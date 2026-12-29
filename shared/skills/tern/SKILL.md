---
name: tern
description: Read, wait on, start or message agent sessions in Tern, run commands on the mini or oracle, and configure Tern (keybinds, plugins, Luau, CSS). Use before any ssh to those machines.
---

# Tern

To see what another agent is doing, wait for it, send it a prompt, or run something on the mini or oracle, read `references/sessions.md`. To find out what a new Tern version offers or breaks for our plugins, read `references/update-check.md`. The rest of this file is about configuring Tern.

Tern's manual ships inside the program and always matches the installed build, so look things up there instead of guessing or browsing:

| Want | Run |
|---|---|
| Every page | `tern docs` |
| The sections holding every word | `tern docs search WORD…` |
| One page | `tern docs guides/commands` |
| The exact plugin API | `tern plugin types DIR` writes `tern.d.luau` there |
| A command's arguments | `tern COMMAND --help` |

In WSL, plain `tern` answers these. If its `--version` differs from `tern.exe --version`, ask `tern.exe`, whose window is the one in use. This skill holds only what the manual doesn't: how this setup is arranged and behavior checked on real builds. Don't copy manual text into it.

## Which machine applies what

The window runs on Windows or the Mac, and a pane can run there or on a connected machine such as the mini. Each machine has its own `settings.json`, plugins folder and logs, and nothing syncs between them. Settle which machine shows the window and which runs the pane before you change anything:

- Which machine applies a setting or runs part of a plugin: `tern docs guides/distribution`, "Remote hosts".
- Where each machine keeps its files: `tern docs concepts/packages`, "Directories".
- Which machine has the log you need: `tern docs guides/debugging`, "Logs".

## The dotfiles setup

Read the file that covers your change before editing `tern/` or a keybind; each holds facts checked on real builds that the docs don't state.

| Changing | Read |
|---|---|
| A key, a setting, a plugin install or link, Karabiner, the Windows app | `references/setup-keys.md` |
| Sidebar, folders, switcher, PR chips, fork, `tern/review` | `references/setup-workspace.md` |
| Floating panels: agent details, comments, copy mode, the scratch terminal; painting on a terminal's cells | `references/setup-panels.md` |
| Extrakto (`tern/workspace/extract`) and its hint letters | `references/setup-extrakto.md` |
| Any mount, `ui.layer`, focus, or shortcut code; rendering or testing a plugin without a live window | `references/verified-behavior.md` |

- Keys live in `tern/keys.json`, never in `settings.json`: `just tern-keys` overwrites the whole `keybinds` map. Run it on the machine that shows the window.
- A plugin reload doesn't apply `settings.json`. Only **Reload settings** (`reload_config`, `ctrl+a>r`) or a restart does, so run it when a chord still does the old thing.

## Instructions

1. Search the manual with `tern docs search`, then read the whole page it names. The table below says where to start.
2. When a guide and a `reference/` page disagree, the reference wins. Check API signatures with `tern plugin types DIR`.
3. Prefer adapting a complete plugin from `tern docs examples/index`, or one of ours in `tern/`, over writing one from scratch.
4. Use only command ids from `reference/actions` and only CSS variables and selectors from the `styles/` pages. Don't invent `settings.json` keys: the manual publishes no full schema, and `cx.settings` exposes the live tree to a window plugin.
5. For a new plugin, run `tern plugin types DIR` so luau-lsp sees the declarations this build ships, then add it to the loop in `just tern-plugin` and run that. `tern plugin list` reports the host half and folder problems but never shows a failing window entry as failed; check Preferences › Plugins or the "Plugin *name* failed to load" toast for that (`tern docs reference/cli`).

## Where to look

Read each with `tern docs PAGE`.

| Task | Pages |
|------|-------|
| Which machine runs what (local vs remote host) | `guides/distribution`, `concepts/architecture`, `guides/io` |
| Keys, commands, overrides | `guides/commands`, `reference/actions` |
| Tab, title, status line, global CSS | `guides/chrome`, `styles/variables`, `styles/css` |
| Window layout, workspaces | `guides/layout`, `examples/workspaces` |
| File and link routing | `guides/routing` |
| Shell hooks, spawn filter | `guides/hooks`, `reference/api-host` |
| Command lenses, blocks, views | `guides/lenses`, `guides/blocks`, `guides/views`, `elements/index` |
| Manifest, directories, ids | `concepts/packages`, `reference/manifest` |
| CLI, errors, limits | `reference/cli`, `reference/errors`, `reference/limits` |
| Native UI from any program | `protocol/index` |
| Agents, scripted windows, screenshots | `scripts/sessions`, `scripts/index`, `scripts/control` |
