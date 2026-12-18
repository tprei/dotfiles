# Dotfiles

My macOS, Linux, and WSL setup for omp, Tern, and desktop shortcuts.

## Start here

Install [just](https://github.com/casey/just) and [GNU Stow](https://www.gnu.org/software/stow/).
From the repo root, list the recipes and link the omp package:

```sh
just
just stow-check omp
just stow omp
just omp-verify
```

Back up conflicting files before stowing. Use `just omp-install` to install or
update omp. Restart running sessions to pick up the new version.

## omp and Tern

- **omp:** Edit the [config](omp/.omp/agent/config.yml), [profiles](omp/.omp/profiles/),
  [rules](omp/.omp/agent/rules/), and [shared skills](shared/skills/) in this
  checkout. Run `just omp-config-check` after changing the setup.
- **Tern:** Run `just tern-keys` on the window machine. It links the
  [plugins](tern/), replaces the [keybindings](tern/keys.json) and selects
  Gruvbox with vertical tabs, which the sidebar takes over. From WSL it targets
  Windows Tern. Run `just tern-host` on every machine that runs panes, including
  WSL. The interactive shell needs `tern`, `python3`, `omp` and `~/.local/bin`
  on `PATH`. In Tern, run
  **Reload plugins** first and **Reload settings** last. Tern 0.9.4 can restore
  old shortcuts when it reloads plugins.
- **iPhone:** Run `just tern-zip`, which writes `tern-plugins.zip` in the repo
  root. Unpack it in the Files app under On My iPhone › Tern › Plugins.

### Tern sidebar

The workspace plugin replaces Tern's native vertical tab list with a sidebar on
the left. It needs a Tern client with `tern.ui.mount` (0.9.55 or newer). Hosts
on Tern 0.9.4 keep working, because only the client loads the workspace plugin.

The sidebar shows pinned agents, folders with their sessions across hosts, and
recently closed conversations. Each session is a row with its agents nested
under it. Folders look like browser tab groups: a colored chip with a line down
its sessions; click the chip to collapse it. A waiting agent is tinted red, shows
how long it has waited since the sidebar saw it start, and shows its question.
Working, done and failed agents show a Bufo at the right of their row; done
stays until you visit it. Idle agents are dim. Only the focused agent shows its
model, branch, pull request and subagents. A strip at the bottom has one Bufo
per agent that is waiting, failed, done or working. `Alt+I` shows each row's
digit and each control's chord. Click a recently closed conversation to open
OMP's resume picker in its directory.

The sidebar works with the pointer and touch, and the chords below are the
keyboard controls. `Alt+W`, `Alt+I` and `Alt+Shift+M` open panels that take the
keyboard. To get Tern's native tab list back, run
`plugin.workspace.toggle_rail` from the palette (`Alt+G`). Run it again to bring
the sidebar back; the choice is kept across restarts.

### Tern shortcuts

| Keys | Action |
| --- | --- |
| `Alt+W` | Find sessions, agents and recent conversations by name, folder or host. `Alt+Shift+L` toggles summaries. |
| `Alt+Shift+G` / `Alt+Shift+T` | Create a folder for this session / move it. Rename or delete folders in the `Alt+G` palette. |
| `Alt+J/K` | Next / previous agent in sidebar order. |
| `Alt+Shift+J/N` / `Alt+Shift+K/P` | Next / previous session in sidebar order. |
| `Ctrl+Alt+1` to `9` / `Alt+Shift+1` to `9` | Focus an agent / a session by its number. |
| `Alt+O` / `Alt+Shift+O` | Jump to the next agent waiting for input / return to where that jump started. |
| `Alt+Shift+B` | Pin or unpin the focused agent. |
| `Alt+Shift+Z` | Collapse or expand the current session's folder. |
| `Alt+Shift+F` | Fork a saved OMP conversation into a right split on the same host. |
| `Alt+M` | Comment on the selected text. Without a selection, quote a line of the current OMP chat. For a range or terminal output use `Alt+[`, select with `v`, then `m` to comment and `q` to return. |
| `Alt+Shift+M` | Review, edit or delete pending comments. |
| `Alt+S` / `Alt+Shift+S` | Deliver pending comments to the focused OMP chat: paste or submit. It asks for confirmation when a comment's quote is not found in that chat. |
| `Alt+A` | Send a quote and question to the window machine's OMP `@advisor` model. Its answer becomes a pending comment. Desktop Tern only; requires `python3` and `omp` on Tern's `PATH`. |
| `Alt+I` | Search active shortcuts. `Alt+F` toggles the sidebar, `Alt+Shift+E` opens Files, `Alt+U` runs Extrakto. |

Folders are logical groups in the sidebar. Use unique session names within each
host. Within a folder, sessions sort by host label, then name, ignoring case.
Pending quotes and notes stay in the workspace plugin's data. When linked from
WSL, the advisor runs in that WSL distribution.

## Desktop setup

### macOS

- **Keyboard and windows:** Move `~/.config/karabiner` aside with
  `mv ~/.config/karabiner ~/.config/karabiner.backup-$(date +%Y%m%d%H%M%S)`.
  `just stow karabiner` must link the whole directory for
  [Karabiner](karabiner/.config/karabiner/karabiner.json) to reload changes. Then
  run `launchctl kickstart -k gui/$(id -u)/org.pqrs.service.agent.karabiner_console_user_server`.
  Hold Caps Lock for [AeroSpace shortcuts](aerospace/.aerospace.toml).
- **Raycast:** Add this checkout's [script directory](raycast/scripts/) in
  **Settings > Extensions > Script Commands**. Set **Hyper Key** to **None**
  so Karabiner owns Caps. `just raycast-import` replaces live settings and hotkeys.
  To save changes back, export **Settings** only and run `just raycast-capture <file>`.
- **Workspace bar:** Install SketchyBar (`FelixKratz/formulae/sketchybar`), `jq`,
  and JetBrains Mono Nerd Font via Homebrew. Run `just stow sketchybar` and
  `brew services start sketchybar`. Enable **Displays have separate Spaces** for
  multiple displays. `just mac-hide-menu-bar` takes effect at the next login.
- **Herdr app:** Run `just herdr-app` to link the [keys](herdr-app/keys.json),
  settings, theme, layout, bufos, and [mods](herdr-app/mods/) into
  `~/.config/herdr-app`. Edited files don't hot-reload, so run
  `just herdr-app reload` afterward. `just stow claude` adds the hook that
  labels Claude terminals for the Reader. See the [mod guide](herdr-app/AGENTS.local.md).

### Windows and WSL

- Install AutoHotkey 2.0.33, GlazeWM 3.10.1, and Zebar 3.3.1. From WSL, run
  `just windows-keyboard` to deploy the [Caps layer and workspace bar](windows/).
  If you used the old Caps remap, apply the [undo file](nvim/caps-to-escape-undo.reg)
  as administrator and reboot first.
- For the Sofle, follow the [USB backup and restore guide](keyboard/sofle/README.md).

## Usage reports and offload

- **Usage:** `just usage` prints provider usage. After `just stow tools`, run
  `systemctl --user daemon-reload`. Enable the [report timer](tools/.config/systemd/user/codex-usage-report.timer)
  on `openclaw` and the [relay timer](tools/.config/systemd/user/codex-usage-relay.timer)
  on WSL with `systemctl --user enable --now <timer>`. Keep the
  [reset expiry guard](tools/.config/systemd/user/omp-reset-expiry-guard.timer)
  on `openclaw` only. It spends expiring credits.
- **iPhone widget:** On `openclaw`, serve `~/.local/state/codex-usage/widget/`
  at `/usage` with Tailscale Serve. Serve [the widget script](scriptable/omp-usage.js)
  at `/omp-usage.js` and [the loader](scriptable/omp-usage-loader.js) at
  `/omp-usage-loader.js`. Paste the loader into a new Scriptable script and
  select it in the widget.
- **Offload:** Run `just stow tools`, then `just sprites-setup <fly-org>` once.
  `off plan` lists tasks and `off run <task>` runs one. See the
  [repo config](offload.toml) and the [offload skill](shared/skills/offload/SKILL.md).

`just private <name>` opens a Git-ignored workspace under `private/`.

### Linear agents

Linear issues assigned to the agent run as omp sessions on `openclaw` and `mini`. The design and security model are in [DESIGN.md](tools/.local/share/linear-agents/DESIGN.md). The code is in `tools/.local/share/linear-agents/`.

- **Linear:** a workspace with team `AG`, and an OAuth app `omp` whose webhook URL is `https://openclaw.tail2fec5e.ts.net:10000/linear/webhook`. Step 0 of the plan covers the rest of the Linear setup, the accounts, and the Windows and WSL settings on `mini`.
- **Credentials:** root-owned, mode 0600, never in git: `/etc/linear-agents/hub-credentials.json` on `openclaw`, `/etc/linear-agents/worker-credentials.json` on each box.
- **Tailscale policy:** replace the admin console's policy with [tailscale-policy.hujson](tools/.local/share/linear-agents/tailscale-policy.hujson) and keep device approval on. The editor runs the policy's tests on save and refuses a policy that would cut your SSH or Tern access. It adds the hub port, `agent`'s Tern port and Funnel on `openclaw`; existing access is unchanged.
- **Per box:** `just linear-agents-bootstrap` once, then `just linear-agents-setup`. The setup installs the code, egress rules, sudo rule and units, copies this checkout's omp config and `off` to the `agent` user, and starts the worker. On `openclaw` it also starts the hub and its Funnel and Serve routes. Rerun the setup after changing the omp config or `projects.json`.
- **Logins for `agent`, once per box:** `sudo -u agent -H gh auth login --with-token` with that box's GitHub token, and the model sign-in inside the sandbox: `sudo -u agent -H /opt/linear-agents/bin/agent-sandbox Dotfiles omp`.
- **New machine:** add its box to `projects.json` and one line to `_linear-agents-box` in the `justfile`.
