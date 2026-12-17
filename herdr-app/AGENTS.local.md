# Thiago's Herdr app setup

Everything personal lives in the dotfiles checkout's `herdr-app/` and is symlinked into `~/.config/herdr-app` by `herdr-app/setup.sh` (`just herdr-app`). Edit the files in the checkout. The TUI config in `herdr/.config/herdr` is separate and must keep working.

## Files

| Path | What it is |
|---|---|
| `keys.json` | Every binding. Alt chords mirror the TUI; keys that need a personal mod sit in `layout:thiago` |
| `settings.json` | Linked, so the app writes zoom and Settings changes into the checkout |
| `themes/` | The whole folder is linked; `gruvbox.json` is the theme, the shipped themes are rewritten by the app |
| `layouts/thiago.json` | The personal layout, based on the shipped `main` |
| `mods/<name>/` | Personal mods, one folder each |
| `bufo/` | Bufo emoji images used by the mods (`image("bufo/<file>")`), unmodified copies from all-the-bufo |
| `tests/` | `node --test` and `python3 -m unittest` tests for the mods' pure logic and the session hook; `just ci` runs them |

## Mods

| Mod | Where it shows | What it does |
|---|---|---|
| `hub` | Right end of the top bar | The commands `hub.nav:<dir>`, `hub.last_pane`, `hub.jump`, `hub.edit_scrollback`, `hub.fork`, `hub.tabrun:<shell line>` (a focused tab that closes on success), `hub.float:<shell line>` (a floating terminal; click it to type), `hub.new_tab` and `hub.new_space[:<machine>]` (a name dialog first, then the tab or space); sets the window title and Dock badge. `hub.edit_scrollback` renders a Codex terminal's rollout as text instead of `hc read`, and starts `nvim --clean` while the lazy lockfile lists plugins that aren't installed |
| `tabbar` | Top bar, left of `hub` | Clone of `tabs` with a dim key hint (`⌥1`..`⌥9`, from the `tab.select:N` bindings) on the first nine tabs that aren't settled. A mod can't see a held Alt while a terminal has focus, so the hints are always on |
| `panebar` | Each pane's header | Clone of `pane` with Fork and Reader buttons on Claude panes |
| `statusline` | Bottom bar | Clone of `workspace-status` with clock, zoom, and the space's machine (its name, or **This computer**) |
| `groups` | Sidebar, top | Clone of `spaces`. Groups are named, collapsible, colored blocks (a filled pill, one bar, a tint) with a `+` menu and right-click menus to create and fill them, shift-click and Cmd-click multi-select, tabs listed under a space that has several, and the group's name, shared repo, and shared branch dropped from its rows. Rows show the agent's icon, state (name color, bufo, tooltip from `agents.since`), and PR pill. Commands: `groups.set`, `groups.new_group`, `groups.menu`, `groups.add_menu`, `groups.clear_selection`, `groups.assign:<space>:<group>`, `groups.delete:<name>`, `groups.move:<name>:up` or `down` |
| `agentlist` | Sidebar, bottom | A one-line strip of counts by state (click a count to jump to the next agent in that state), or with `agentlist.toggle` the clone of `agents` with PR pills, one name per row, and a machine tag (`vps/t7`) on agents on a remote machine. Commands: `agentlist.toggle`, `agentlist.next:blocked`, `done`, or `working`. Publishes `prci` and `agents.since` and sets the agent order in both modes, so it must stay in the layout |
| `vicopy` | Overlay | Vim copy mode on the focused terminal |
| `extrakto` | Overlay | Picks words, paths, URLs, and lines from terminal output, with the filters in the TUI's `~/.config/herdr/extrakto/extrakto.conf` (`just stow herdr`) plus `~/.config/extrakto/extrakto.conf` |
| `claude-reader` | Overlay or pane | Renders a Claude or Codex session from its transcript, with pending comments pasted to the prompt; `claude-reader.target:<address>` points an open Reader at another terminal. `y` on one code block copies it without its fences |
| `annotate` | Floating block, popups, and a card | Annotates text selected in a terminal pane; shares the pending list `review.items` with `claude-reader` and pastes it to the prompt |
| `linkfix` | Link handler (`link.js`) | Opens the full URL when a Cmd-clicked link was hard-wrapped; `extrakto` reuses its helper |
| `quiet-toast` | The layout's `toast` | Small fading pill for quick confirmations, slim card for everything else |
| `cheatsheet` | Overlay | Searchable list of every key, including the mods' own |
| `whichkey` | Floating block, bottom center | `whichkey.toggle` (`⌥/`) shows a one-line strip of key hints built from the live `global` and `layout:<layout>` bindings, without taking focus, and sets `whichkey.on` for 6 s; while it's on, `groups` puts the `space.select:N` digit before the first nine spaces (position in `spaces()`) and `agentlist` the `agent.select:N` digit before the first nine agents (its `setAgentOrder` order) |

## Shared state

Mods can't import each other, so they meet through shared state:

- `prci` (written by `agentlist`): `{ [terminalAddress]: { number, url, state, ci, ciUrl } }`, from `gh pr view` in each agent's repo and branch.
- `agents.since` (written by `agentlist`): `{ [terminalAddress]: <ms> }`, when that agent's state last changed (done and idle count as one state).
- `review.items` (written by `annotate`, `claude-reader`, and `vicopy`): the pending comments `annotate` and `claude-reader` paste to the prompt.

## Conventions

- **Reload after editing.** A symlinked mod, layout, or theme does not hot-reload on save. Run `touch -h ~/.config/herdr-app/mods/<name>` (or `just herdr-app reload` for everything), then `herdr-app check ~/.config/herdr-app/mods/<name>` and `herdr-app status`. The reload happens when the window draws its next frame; `herdr-app shot` forces one when the window is idle or hidden.
- **Mod commands are testable from a shell.** `herdr-app do <mod>.<command>` and `herdr-app do <mod>.<command>:<arg>` deliver `"command"` or `"command:arg"` to a shown copy's `nextCommand()`.
- **Keyboard-driven mods keep their keys in `mods/<name>/keys.json`**: an array of `{ "keys": "j", "action": "down", "about": "Move down" }`. The mod loads it at `init` to build its keymap, runs the same actions for `<mod>.<action>` commands, and `cheatsheet` reads it. `keys` uses the `keys.json` spelling (`ctrl-d`, `shift-g`, `escape`, `enter`, `tab`).
- **Pure logic goes in its own module** with no `herdr` or `gpui-kit` imports, tested from `herdr-app/tests/`.
- **Claude terminals carry labels** set by the SessionStart hook `claude/.claude/hooks/herdr-app-session.py` (`just stow claude`): `claude.session` (session ID) and `claude.transcript` (absolute path). Read them from `terminals()[i].labels`; they are absent for sessions started before the hook existed. Run from Codex with `--agent codex`, the same hook sets `codex.session` and `codex.transcript` (the rollout under `~/.codex/sessions`); without the labels, a terminal's rollout is the newest one whose first line has the terminal's `cwd` and isn't a subagent's.
- **Paste without Enter** goes through the clipboard: save it (`cx.read_from_clipboard()`), write the text (`cx.write_to_clipboard()`), `pane.focus {terminal}`, `terminal.paste`, then restore the clipboard. herdr-core's `send` always presses Enter. Claude Code collapses a long paste into a `[Pasted text #N +M lines]` placeholder and expands it when the same text is pasted again, so count the placeholders on screen before and after the paste and paste once more when the count went up, before Enter and before restoring the clipboard. An image on the clipboard can't be read back, so it isn't restored.
- **Buttons show their hotkey.** When a button has a key and there's room, put the key on it, small and dim, after the label (`Paste to prompt  ⌥S`); otherwise in its tooltip. Read app-level keys from `keys()` (as the shipped `new-menu` does), never hardcode them, and use the macOS glyphs (`⌥ ⇧ ⌃ ⌘ ⏎`). Every action a mod offers by mouse also has a key.
- **Confirm quiet actions with a short toast.** An action whose result isn't otherwise visible (copied, annotation added, pasted to prompt) posts `notify({ title, icon, timeout: 1200 })` with a two- or three-word title ("Copied", "Annotation added") and the matching bufo as `icon`. No toast when the result is already on screen.
- **Every new surface gets a bufo**: overlays, dialogs, cards, windows, primary buttons, comments, and empty or error states. The images are in `bufo/` (`image("bufo/<file>").w(n).h(n).flex_none()`); the `bufo` skill (`shared/skills/bufo/SKILL.md`) has the meanings, sizes, and rules.
- **One look for agent state.** `t.blocked`, `t.done`, `t.working`, and `t.idle` color it; red means needs you or a failed CI and nothing else. A row's name is `t.blocked` when blocked, `t.foreground` when working, done, or active, and `t.muted` when idle; a blocked row sits on `t.blocked + "2e"` with a pulsing 3 px `t.blocked` bar at its left edge, a semibold name, and a solid red chip with how long it has waited before its bufo; group headers and the strip show a solid red count. The state bufo is at the row's right end, with nothing there when idle.
- **The sidebar is scaled by one factor.** `mods/groups/scale.js` and `mods/agentlist/scale.js` hold the same `SCALE` (1.12); every size in the two lists goes through it (the rail, menus, and dialogs don't), so its row bufos and icons are 18 px. Change both files together, and the layout's `agents` size and min with the strip's height.
- **One PR pill.** `mods/groups/pill.js` (`prPill(t, id, pr)` with `pr` in the `prci` shape) is copied byte for byte into each mod that draws one; a test compares the copies. Change the pill there and copy it, never restyle it in one mod.
- Use `theme()` colors, native animations instead of redraw timers, and never keep a `cx`.
