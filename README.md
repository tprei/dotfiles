# Dotfiles

My macOS, Linux, and WSL setup for omp, Tern, and desktop shortcuts.

![Each package in this checkout is linked into $HOME with just stow, or deployed with its own just recipe](assets/diagrams/stow.png)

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

![just tern-keys sets up the window machine, just tern-host every pane host, and just tern-zip the iPhone](assets/diagrams/tern.png)

- **omp:** Edit the [config](omp/.omp/agent/config.yml), [profiles](omp/.omp/profiles/),
  [rules](omp/.omp/agent/rules/), and [shared skills](shared/skills/) in this
  checkout. Run `just omp-config-check` after changing the setup, and `just ci`
  or `off run <task>` before opening a pull request.
- **Models:** Shared agents name a role (`@task`, `@explore`, `@review`), and each
  profile's `modelRoles` picks the model. Claude Code, Codex, and Pi pin models in
  their own agent files or settings. `tools/tests/model-routing.test.ts` holds the
  models each kind of work may use; change it together with a pin.
- **Tern:** Run `just tern-keys` on the window machine. It links the
  [plugins](tern/), replaces the [keybindings](tern/keys.json), selects Gruvbox
  and sets vertical tabs, which the sidebar takes over, in a 272px column whose
  edge you can drag. Then it reloads Tern's plugins. From WSL it targets
  Windows Tern. Run `just tern-host` on every machine that runs panes, including
  WSL. The interactive shell needs `tern`, `python3`, `omp` and `~/.local/bin`
  on `PATH`. Reloading plugins makes Tern fall back to the shortcuts it started
  with and does not apply `settings.json`, so the workspace plugin runs
  **Reload settings** each time it loads. If a chord
  still runs an old action, run **Reload settings** yourself (`Ctrl+A` then
  `R`). From WSL, `just tern-keys` also copies [`wsl-pane.cmd`](tern/wsl-pane.cmd)
  into `%APPDATA%\Tern` and makes it Tern's shell, so every new terminal runs
  WSL and knows its Tern pane.
- **iPhone:** Run `just tern-zip`, which writes `tern-plugins.zip` in the repo
  root. Unpack it in the Files app under On My iPhone › Tern › Plugins.

### Agent board

The Agent board is a live page of every omp chat running on one machine. With a
chat from that machine in front, search for `agent` in Tern (on the phone: Menu,
then the search icon) and pick **New Agent board block**. Tern leaves it out
while a chat from another machine is in front, and its own **New board block** is
an unrelated task board. The Agent board opens in its own tab, so it stays in the
menu. The phone needs no plugin; `just tern-host` adds the board to the machine
that runs the panes.

**Needs you** lists the chats that wait for an answer or a permission, longest
wait first. Below it, every Tern folder is one epic with its chats, their running
subagents and its open pull requests, so keep one folder per epic. A pull request
belongs to the folder whose chat opened it or has its branch checked out; the
rest are under **Other pull requests**. Tap a chat to open it or a pull request
to see it on GitHub. A chat opens through a `tern://omp` link that names the
machine by its hostname, so connect to it in Tern under that name.

**Start lead** opens a chat in that folder with the [lead skill](shared/skills/lead/SKILL.md).
A lead reads the epic, asks you one decision at a time in a form with its
recommendation already picked, and builds through its own subagents. The board
shows it as **Lead** with its open tasks, five at most, read from its todo list.
Pick **Not now** in a form to skip a question. **Cancel** stops the lead until
you write to it again. Close the chat to end the lead and drop its list.

Nothing on the board is written by hand or by an agent. It reads the omp logs
every 5 seconds and GitHub every minute, so a closed chat or a merged pull
request disappears by itself.

### Tern sidebar

The workspace plugin replaces Tern's native vertical tab list with a sidebar on
the left. It needs a Tern client with `tern.ui.mount` (0.9.55 or newer). Hosts
on Tern 0.9.4 keep working, because only the client loads the workspace plugin.

The sidebar shows pinned agents, folders of terminals, and recently closed
conversations. A terminal is a Tern tab: an agent shows as an agent row, any
other tab as a plain terminal row. A folder is every Tern session with the same
name, on every host, so Tern itself keeps what is in each folder; the word
"session" never appears. A folder's heading names its host, or each run of rows
does when the folder spans hosts. Click a heading to collapse it, right-click it
to rename, color, lock or close it, and drag a row onto another folder to move
that terminal. A terminal moves between folders on its own machine only. A
waiting agent is tinted red, shows
how long it has waited since the sidebar saw it start, and shows its question.
Working, done and failed agents show a Bufo at the right of their row; done
stays until you visit it. Idle agents are dim. Only the focused agent shows its
model, branch and subagents. A row whose branch has an open pull request shows
a chip with its number, or the size of its stack, and the state of its checks;
click it for the stack's checks. A strip at the bottom has one Bufo
per agent that is waiting, failed, done or working. `Alt+I` shows each row's
digit and each control's chord. Click a recently closed conversation to open
OMP's resume picker in its directory.

The sidebar works with the pointer and touch, and the chords below are the
keyboard controls. `Alt+W`, `Alt+I`, `Alt+M`, `Alt+Y`, `Alt+Shift+Y` and
`Alt+Shift+M` open panels that take the keyboard. To get Tern's native tab list back, run
`plugin.workspace.toggle_rail` from the palette (`Alt+G`). Run it again to bring
the sidebar back; the choice is kept across restarts.

### Tern shortcuts

| Keys | Action |
| --- | --- |
| `Alt+W` | Find folders, terminals and recent conversations by name, folder or host. `Alt+Shift+L` toggles summaries. |
| `Alt+C` / `Alt+Shift+C` | New terminal in the current folder: here / on a host you pick. With one connected host `Alt+Shift+C` opens it at once; `Enter` keeps the current host. The sidebar's "…" menu does the same. |
| `Alt+Shift+G` / `Alt+Shift+T` | New folder with a fresh terminal, or a jump to that folder when this machine already has it / move the focused terminal to a folder, new or existing. An agent moves alone; any other terminal moves with its splits. |
| `Alt+Shift+R` | Rename the current folder on every host that has it. Giving two folders on different hosts the same name merges them. |
| `Alt+J/K` | Next / previous terminal in sidebar order. |
| `Alt+Shift+J/N` / `Alt+Shift+K/P` | Next / previous folder in sidebar order. |
| `Ctrl+Alt+1` to `9` / `Alt+Shift+1` to `9` | Focus a terminal / a folder by its number. |
| `Alt+O` / `Alt+Shift+O` | Jump to the next agent waiting for input / return to where that jump started. |
| `Alt+Shift+B` | Pin or unpin the focused agent. |
| `Alt+Shift+Z` | Collapse or expand the current folder. |
| `Alt+Shift+F` | Fork a saved OMP conversation into a right split on the same host. |
| `Alt+M` | Comment on the selected text. Without a selection in an OMP chat, every message, reply and visible tool call gets one or two letters in the margin: type them to quote that block. `V` then two blocks quotes the range, `Esc` leaves. `J`/`K` scroll three lines, `D`/`U` half a page, `G`/`Shift+G` jump to the top and bottom; `Ctrl+E`/`Ctrl+Y`, `Ctrl+D`/`Ctrl+U` and `Ctrl+F`/`Ctrl+B` work too. Trim the quote in the comment window to the part you mean. Blocks with a pending comment stay tinted. |
| `Alt+Y` | Copy mode for a chat: a cursor on the text, moved with `H`/`J`/`K`/`L`, `W`/`B`/`E`, `0`/`$`, `{`/`}` (previous / next block), `(`/`)` (sentence), `G`/`Shift+G`. `V` selects characters, `Shift+V` lines, `Y` or `Enter` copies, `C` comments on the selection, `/` searches and `N`/`Shift+N` repeat it, `Esc` leaves. `J`/`K` move by source line, so a wrapped paragraph is one line. The view does not follow the cursor: scroll with `Ctrl+D`/`Ctrl+U`, `Ctrl+E`/`Ctrl+Y`, `Ctrl+F`/`Ctrl+B`. It starts at the mouse selection when there is one, else at the newest message. |
| `Alt+Shift+Y` | Copy a block of the OMP chat, picked like `Alt+M` without a selection. |
| `Alt+Shift+M` | Focus the pending comments. The focused chat's comments show in a tray at the window's top right, and their text stays highlighted in the chat. In the tray: `J`/`K` select, `Enter` edits, `X` removes, `Shift+X` clears, `Ctrl+Enter` pastes them to the prompt, `Shift+Enter` sends, `Esc` leaves. In the comment window `Enter` saves, `Ctrl+Enter` saves and pastes, `Shift+Enter` adds a line. |
| `Alt+S` / `Alt+Shift+S` | Deliver the focused chat's pending comments without opening the tray: paste or submit. It asks for confirmation when a comment's quote is not found in that chat. |
| `Alt+D`, `Ctrl+A` `D` | Review what a terminal's branch changed, in a block beside it: the diff against the pull request's base (trunk without one), uncommitted and untracked files included. `J`/`K` lines, `]`/`[` hunks, `N`/`P` files, `V` selects a range, `M` comments on it (the comment joins that agent's pending comments), `R` marks the file reviewed until it changes again, `Shift+R` reloads, `Q` closes. Also "Review changes" in an agent row's menu. |
| `Alt+P`, `Ctrl+A` `Shift+P` | Checks for the focused terminal's pull request stack, base first: `J`/`K` select, `Enter` opens the pull request, `O` its failing check, `F` pastes a fix request into the agent's prompt, `Y` copies the link. |
| `Alt+A` | Send a quote and question to the window machine's OMP `@advisor` model, from the selection or a picked block. Its answer becomes a pending comment. Desktop Tern only; requires `python3` and `omp` on Tern's `PATH`. |
| `Alt+I` | Search active shortcuts. `Alt+F` toggles the sidebar, `Alt+Shift+E` opens Files. |
| `Alt+U` | Extrakto. Letters appear on the URLs, paths, quoted text and commit hashes on screen; in an OMP chat they appear on inline code, links and code blocks. Type a letter to copy. `Space` switches to pasting into the pane, `/` lists everything in the tab's last 2000 lines, `Esc` or `Alt+U` again closes. The scroll keys of `Alt+M` work here and the letters follow. A letter keeps its text while new output arrives. |

Within a folder, terminals sort by host label, then by tab order. A folder's
color, order and collapsed state belong to the workspace plugin on that client.
Pending quotes and notes stay in the workspace plugin's data. When linked from
WSL, the advisor and this machine's pull request lookup (`gh`) run in that WSL
distribution. For a remote host's terminals the lookup runs `gh` on that host
over SSH, as the user in the host's Tern address, so it needs SSH access from
this machine and `gh` signed in there. The review block runs on the terminal's
own host: `just tern-review-host ADDRESS` copies it to a remote host.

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
- `Caps+F` forks the OMP chat in Tern's focused pane into a right split. The
  chat must run in a terminal opened after `just tern-keys` made
  `wsl-pane.cmd` Tern's shell, and `just tern-host` must have linked
  `tern-omp-fork` in WSL. A failure shows in the new pane.
- For the Sofle, follow the [USB backup and restore guide](keyboard/sofle/README.md).

## Usage reports and offload

![Changes are checked with just omp-config-check, just ci, or off run on Sprite workers before a pull request](assets/diagrams/checks.png)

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

The diagram sources live in [assets/diagrams](assets/diagrams/). Run `just diagrams`
after editing them.
