---
name: tern
description: Read, wait on, start or message agent sessions in Tern, run commands on the mini or oracle, and configure Tern (keybinds, plugins, Luau, CSS). Use before any ssh to those machines.
---

# Tern

To see what another agent is doing, wait for it, send it a prompt, or run something on the mini or oracle, read `references/sessions.md`. The rest of this file is about configuring Tern.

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

Both setups happen, so first settle which machine shows the window and which runs the panes:

- Local: the window and its panes on one machine (the Mac, or `tern` inside WSL).
- Remote: the Mac window attached to WSL as a remote host (`tern remote`). WSL panes run in WSL's daemon, and one window can mix local and remote panes.

Each machine reads its own `settings.json` and plugins folder; nothing syncs between hosts.

| Config | Applied by |
|--------|------------|
| `keybinds`, `keymap`, `keymap_prefix`, window halves (`tern.bind`, `tern.command`, overrides, routes, chrome, layout, `tern.css`) | The machine showing the window, for every pane in it, remote ones included |
| Host halves (blocks, lenses, hooks, the `spawn` filter) | The machine whose panes they serve: WSL's daemon for WSL panes |
| Manifest `styles` | Either: a remote host's Ready plugins install theirs in your window; its `tern.css` sheets don't travel |
| `plugins`, `plugins_disabled` | Each machine, for its own plugins folder |

| Machine | `<config>` (`settings.json`, `plugins/`) | `<state>` (`plugin-data/<id>/`) |
|---------|------------------------------------------|-------------------------------|
| macOS | `~/Library/Application Support/Tern` | same |
| Linux, WSL | `~/.config/tern` | `~/.local/state/tern` |
| Windows | `%APPDATA%\Tern` | `%LOCALAPPDATA%\Tern` |

`TERN_CONFIG_DIR` overrides both. Remote pitfalls:

- A plugin whose host half should serve WSL panes goes on WSL too: run `tern plugin install` in a pane on that host. Plugins with both halves go on both machines.
- Window-half `tern.fs` and `tern.process` act on the window's machine, so checking a remote pane's `pane.cwd` reads the wrong disk. Do file checks in a host half installed on that host.
- Disabling a plugin on the Mac leaves it on in WSL, and the other way round. **Reload plugins** reloads every attached host.
- Host halves log to `tern-daemon.log` on their own machine, window halves to the window's `tern.log`. Log folders: `~/Library/Logs/Tern` on macOS, `~/.local/state/tern/logs` on Linux and WSL, or `$STENCIL_LOG_DIR`. **Open logs and app state** opens the window machine's folder, so read a WSL host half's errors inside WSL. `STENCIL_LOG` works only in the environment of the process running the half: the window for window halves, that machine's daemon for host halves (`tern docs guides/debugging`).

Pages: `guides/distribution`, `concepts/security`, `concepts/architecture`, `concepts/packages`.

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
5. For a new plugin, run `tern plugin types DIR` so luau-lsp sees the declarations this build ships, then `tern plugin link DIR`. `tern plugin list` reports the host half and folder problems but never shows a failing window entry as failed; check Preferences › Plugins or the "Plugin *name* failed to load" toast for that (`tern docs reference/cli`).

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
