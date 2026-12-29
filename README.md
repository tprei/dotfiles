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
  Windows Tern and copies the plugins to the Windows disk, so run
  `just tern-plugin` after you edit one. Run `just tern-host` on every machine
  that runs panes, including WSL. The interactive shell needs `tern`,
  `python3`, `omp` and `~/.local/bin` on `PATH`. Reloading plugins makes Tern
  fall back to the shortcuts it started with and does not apply
  `settings.json`, so the workspace plugin runs
  **Reload settings** each time it loads. If a chord
  still runs an old action, run **Reload settings** yourself (`Ctrl+A` then
  `R`). From WSL, `just tern-keys` also copies [`wsl-pane.cmd`](tern/wsl-pane.cmd)
  into `%APPDATA%\Tern` and makes it Tern's shell, so every new terminal runs
  WSL and knows its Tern pane. After Tern updates, the workspace plugin opens a
  background tab where omp reads what changed and reports what these plugins
  should use or fix ([steps](shared/skills/tern/references/update-check.md)).
- **iPhone:** Run `just tern-zip`, which writes `tern-plugins.zip` in the repo
  root. Unpack it in the Files app under On My iPhone › Tern › Plugins.
- **Other machines:** `on mini 'command'` runs bash on another machine without a
  second round of quoting, and `tern-tell AGENT 'text'` sends a prompt to any
  agent the Tern window shows. Both have `--help`. `on` takes host names from
  `~/.ssh/config`, which is not in this repo. Add this there, with the right
  user and Tailscale address, so calls share one connection:

  ```
  Host mini
      HostName 100.x.y.z
      User me
      ControlMaster auto
      ControlPath ~/.ssh/cm-%C
      ControlPersist 10m
      ServerAliveInterval 15
      ServerAliveCountMax 4
  ```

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
that terminal. A terminal moves between folders on its own machine only.
`Shift`-click a row to select every row from the last one you clicked, across
folders too. The button at the bottom, or a right-click on a selected row,
closes them all after one confirmation that names what is still running. `Esc`
or a plain click drops the selection. A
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
| `Alt+Shift+F` | Fork a saved OMP conversation into a new tab, on the same host and in the same folder. `Hyper+F` (Raycast) does the same from anywhere on the Mac. |
| `Alt+Shift+-`, `Ctrl+A` `!` | Move the focused split pane into its own new tab. Its program keeps running. |
| `Alt+M` | Comment on the selected text. Without a selection in an OMP chat, every message, reply and visible tool call gets one or two letters in the margin: type them to quote that block. `V` then two blocks quotes the range, `Esc` leaves. `J`/`K` scroll three lines, `D`/`U` half a page, `G`/`Shift+G` jump to the top and bottom; `Ctrl+E`/`Ctrl+Y`, `Ctrl+D`/`Ctrl+U` and `Ctrl+F`/`Ctrl+B` work too. Trim the quote in the comment window to the part you mean. |
| `Alt+Y`, `Alt+[` | Copy mode, in any terminal or chat. Vim motions with counts: `H`/`J`/`K`/`L`, `W`/`B`/`E` and `Shift` for words split at blanks, `0`/`^`/`$`, `{`/`}`, `(`/`)`, `G`/`Shift+G`, `Ctrl+D`/`U`, `Ctrl+F`/`B`, `Ctrl+E`/`Y`. The view stays still until the cursor leaves it. `V` selects characters, `Shift+V` lines, `O` jumps to the selection's other end. `/` and `?` search as you type: `Enter` keeps the match, `Esc` goes back to where you were, `N`/`Shift+N` repeat. `Y` or `Enter` copies and leaves, `Esc` or `Alt+Y` leaves. |
| `C` in copy mode | Comment on the selection or the line. `Enter` saves and puts you back on the same spot, so you can keep reading and add more. `[`/`]` go to the previous and next comment; on one, `C` edits it and `X` deletes it. `Ctrl+Enter` sends all of them, `Shift+Enter` pastes them into the prompt. |
| `Alt+Shift+M` | Comments panel. It opens by itself, without the keyboard, for a terminal with pending comments; each one is numbered like its mark on the text. `J`/`K` select, `Enter` edits, `O` shows the quote, `X` deletes, `Shift+X` clears, `Ctrl+Enter` sends, `Shift+Enter` pastes, `Esc` goes back to the terminal. In the comment window `Enter` saves, `Shift+Enter` adds a line, `Ctrl+Enter` saves and sends all. |
| `Alt+S` / `Alt+Shift+S` | Paste / send the focused terminal's comments from anywhere. They go to the agent in that terminal; from a shell prompt, to the agent in the same tab, else to one you pick. |
| `Alt+Shift+H`, `Ctrl+A` `I` | Agent panel. For an OMP chat, first two plain lines: what you asked and what it is doing now, written by OMP's `@tiny` model while the panel shows that chat. Then context, cost with the subagents' share, todos, subagents, tokens and cache use, branch, pull request and comments. For any other terminal: its directory, running command and last result. `H`/`L` switch to all agents and to the provider limits, `J`/`K` and `Enter` jump to an agent. Every panel moves by its header and resizes at the corner; a double-click on its title puts it back. |
| `Alt+.`, `Ctrl+A` `U` | Provider limits and API cost: how full each limit is, when it resets or runs out, and what the last 24 hours and the last 30 days cost, by hour and by day. The card at the bottom of the sidebar shows the same in short and opens it with a click. |
| `Alt+;` | Scratch terminal, floating over the current one. Again hides it with its shell still running. |
| `Alt+D`, `Ctrl+A` `D` | Review what a terminal's branch changed, in a popup: the diff against the pull request's base (trunk without one), uncommitted and untracked files included. It opens on the files that matter most (code and config before tests, tests before docs, never lock files or generated ones) and says what it left out; `A` shows all. `J`/`K` lines, `]`/`[` hunks, `N`/`P` files, `V` selects a range, `M` comments on it (the comment joins that agent's pending comments), `R` marks the file reviewed until it changes again, `Shift+R` reloads. `Q`, `Alt+D` again or a click outside closes it. Also "Review changes" in an agent row's menu. |
| `Alt+P`, `Ctrl+A` `Shift+P` | Checks for the focused terminal's pull request stack, base first: `J`/`K` select, `Enter` opens the pull request, `O` its failing check, `F` pastes a fix request into the agent's prompt, `Y` copies the link. With more than eight checks, the passed ones fold into one line; `E` opens it. |
| `Alt+A` | Send a quote and question to the window machine's OMP `@advisor` model, from the selection or a picked block. Its answer becomes a pending comment. Desktop Tern only; requires `python3` and `omp` on Tern's `PATH`. |
| `Alt+I` | Search active shortcuts. Holding `Alt` shows the ones that start with it, the most useful first. `Alt+F` toggles the sidebar, `Alt+Shift+E` opens Files. |
| `Alt+Shift+Y`, `Ctrl+A` `Tab` | Extrakto: the words, paths, URLs, quotes, hashes and lines of this terminal or the whole tab, newest first. Type to filter; `Enter` copies, `Ctrl+Enter` pastes into the terminal, `Ctrl+O` opens, `Ctrl+E` edits, `Ctrl+F` changes the kind, `Ctrl+G` the scope. `Ctrl+L` puts letters on the text on screen instead: type one to copy it, `Space` switches to pasting, `/` goes back to the list. `Alt+U` opens it too, except on a Mac where Shottr has that key. |
| `Ctrl+A` `Shift+Y` | Copy a block of the OMP chat, picked like `Alt+M` without a selection. |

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
- **Workspace swipe:** `just workspace-swipe` builds [the app](macos/WorkspaceSwipe/)
  that switches AeroSpace workspaces on a three-finger swipe and starts it at login.
  Swipe right for the next workspace, left for the previous one. A plain sheet
  hides the wallpaper behind the windows while they move. Allow it in
  **System Settings > Privacy & Security > Input Monitoring**. It needs an Apple
  Development certificate and turns off macOS's own three-finger swipe between
  Spaces. Four fingers still switch Spaces.
- **Raycast:** Add this checkout's [script directory](raycast/scripts/) in
  **Settings > Extensions > Script Commands**. Set **Hyper Key** to **None**
  so Karabiner owns Caps. `just raycast-import` replaces live settings and hotkeys.
  To save changes back, export **Settings** only and run `just raycast-capture <file>`.
- **Workspace bar:** Install SketchyBar (`FelixKratz/formulae/sketchybar`), `jq`,
  and JetBrains Mono Nerd Font via Homebrew. Run `just stow sketchybar` and
  `brew services start sketchybar`. Enable **Displays have separate Spaces** for
  multiple displays. The bar sits at the bottom, below the windows, so keep the
  macOS menu bar visible and the Dock on the left or right. Restart AeroSpace
  after showing or hiding the menu bar, or windows keep their old size.
- **Usage panel:** `just usage-bar` builds [the app](macos/UsageBar/) behind the
  bar's usage item and starts it at login. Click the item for the limits of each
  subscription. On each bar, the tick marks how much of the window has passed.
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
- `Caps+T` puts the focused window back into the tiling layout when it is stuck
  floating or covering the workspace bar and taskbar.
- `Caps+F` forks the OMP chat in Tern's focused pane into a new tab. The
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
  on `openclaw` only. It checks hourly and spends a saved reset in the last
  3 hours before it expires.
- **iPhone widget:** On `openclaw`, serve `~/.local/state/codex-usage/widget/`
  at `/usage` with Tailscale Serve. Serve [the widget script](scriptable/omp-usage.js)
  at `/omp-usage.js`, its signature at `/omp-usage.js.sig`, and
  [the loader](scriptable/omp-usage-loader.js) at `/omp-usage-loader.js`. Paste
  the loader into a new Scriptable script and select it in the widget. The loader
  runs only script versions signed on the Mac. After editing the script, bump
  `SCRIPT_VERSION` and run `just scriptable-sign`.
- **Offload:** Run `just stow tools`, then `just sprites-setup <fly-org>` once.
  `off plan` lists tasks and `off run <task>` runs one. It prints the result, any
  errors and the path of the full log. Add `-v` to stream everything. See the
  [repo config](offload.toml) and the [offload skill](shared/skills/offload/SKILL.md).
  On a machine with 8 GB of memory or less, omp sends every check to a Sprite, and
  `off local -- '<command>'` runs what has to stay, one at a time. Bigger machines
  send only the tasks in `offload.toml`. A repo changes this with a line above its
  first table: with `sprites_up_to_gb = 16`, machines with 16 GB or less send it all
  and bigger ones run its tasks themselves. Git hooks ask with `off runs-here`, which
  exits 0 only when checks can run freely on this machine.

`just private <name>` opens a Git-ignored workspace under `private/`.

The diagram sources live in [assets/diagrams](assets/diagrams/). Run `just diagrams`
after editing them.
