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
- **Tern:** Run `just tern-keys` on the machine that shows the window. From WSL,
  it targets Windows Tern. The recipe links the [plugins](tern/) and merges the
  [keys](tern/keys.json). Choose **Reload settings** in Tern afterward.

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
