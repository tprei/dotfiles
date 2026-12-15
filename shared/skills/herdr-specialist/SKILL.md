---
name: herdr-specialist
description: Quick reference for the user's Herdr keybindings, spaces, tabs, panes, copy mode, extract picker, Reader, annotations, and config, for both the Herdr desktop app (herdr-app/ in the dotfiles checkout) and the Herdr TUI (herdr/.config/herdr/config.toml)
---

# Herdr specialist

Answer questions about the user's Herdr keys and configuration, and change them. The user runs the Herdr desktop app (`herdr-app` with herdr-core, `hc`) and keeps the Herdr TUI (`herdr`) working as a fallback; they are separate programs with separate config. To control a live TUI session through the CLI, use the `herdr` skill instead.

**Announce at start:** "I'm using the herdr-specialist skill to answer your Herdr question."

## When to use

- Keybinding questions: "how do I split in Herdr?", "what's the key for the next space?", "how do I get into copy mode?"
- Checking or changing the app's `herdr-app/` (keys, settings, theme, layout, mods) or the TUI's `herdr/.config/herdr/config.toml` in the dotfiles checkout.
- The user's extras: copy mode, the extract picker, the Reader for Claude and Codex sessions and its comments, annotations, groups, Fork, and the which-key strip in the app; the extrakto popup and checkpoints in the TUI.

## Process

### 1. Pick the program

A session inside the app has `HC_TERMINAL_ID` set and no `HERDR_ENV`; inside the TUI, `HERDR_ENV=1`. Otherwise ask which one the question is about, or answer for the app and note the TUI key when it differs.

### 2. Check the user's config

The dotfiles checkout is wherever `readlink ~/.config/herdr-app/keys.json` points, minus `herdr-app/keys.json`.

- **App:** run `herdr-app --skill`, then read `~/.config/herdr-app/AGENTS.md` (the app's guide) and `~/.config/herdr-app/AGENTS.local.md` (this setup's files, mods, and conventions). `herdr-app/keys.json` is the source of truth for keys; each keyboard-driven mod lists its own keys in `herdr-app/mods/<name>/keys.json`.
- **TUI:** read `herdr/.config/herdr/config.toml` (stowed to `~/.config/herdr/config.toml`); it overrides Herdr's defaults. `herdr --default-config` prints the defaults and the accepted key syntax.

### 3. Answer or edit

Give the shortest correct answer: a key, a table, or a config snippet.

- **App edits:** change the files in the checkout's `herdr-app/`, never the shipped mods or layouts. Symlinked files don't hot-reload, so run `just herdr-app reload`, then `herdr-app check ~/.config/herdr-app/mods/<name>` for a mod and `herdr-app status` (its `errors` must be empty). Confirm a visual change with `herdr-app shot`. New mods or layouts need `just herdr-app` to link them.
- **TUI edits:** run `herdr config check` and reload with prefix `r`. Custom commands and plugins run on the server that owns the panes, so a remote machine reads its own dotfiles checkout: pull there and run `herdr server reload-config`.

## Output

A one-line answer, a short table, or a validated config change.

## Learned rules
- To start an agent session the user can see in the app, use `herdr-app do tab.new '{"name": ..., "argv": ["claude"], "task": ..., "focus": false}'`; `hc run` starts a terminal the app doesn't show.
- `hc send` delivers text as an agent message (`<hc from="t5f">...</hc>`), not keystrokes; never use it to run slash commands or close a session.
