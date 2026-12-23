# Keys, reloads, and plugin installs in the dotfiles

Paths starting with `references/` are relative to the skill folder; other paths are relative to the dotfiles checkout.

- Keys live in `tern/keys.json` (`keymap`, `keymap_prefix`, `option_as_alt`, `keybinds`; the SDK docs never name `option_as_alt`). `just tern-keys` merges it into the current machine's `settings.json` with `jq '.[0] + .[1]'`, a shallow merge: each top-level key in `keys.json` replaces the one in `settings.json`, so the whole `keybinds` map is overwritten and chords added in Preferences are dropped. Add chords to `keys.json` instead. Stow can't own `settings.json` because Tern rewrites it on every preference change. Run it on the machine that shows the window (the Mac for the remote setup). Run **Reload plugins** (`reload_plugins`) before **Reload settings** (`reload_config`). On 0.9.4 reloading plugins can bring back the window's startup keybindings.

- On the Mac, the complex-modifications rule in `karabiner/.config/karabiner/karabiner.json` remaps the left modifiers, and its `frontmost_application_if`/`unless` conditions decide whether Tern (bundle id `so.stencil.tern`) gets the terminal or the GUI mapping. `keybinds` chords name the modifier Tern receives after the remap, so read the rule's current manipulators and conditions before choosing `ctrl`, `alt`, or `cmd`, and confirm a chord in Tern itself. A window running in WSL sees no Karabiner, and there `cmd`/`super` is the Windows key (`references/docs/reference/actions.md#chords`).

- Binary: the Windows app is `tern.exe` (`%LOCALAPPDATA%\Programs\Tern`, on WSL's `PATH`), with shells into WSL through `%APPDATA%\Tern\wsl-pane.cmd`. Run from WSL, `just tern-keys` and `just tern-plugin` target that Windows install (`WSL_DISTRO_NAME` set). The plugin link points at a `\\wsl.localhost` path Windows can't watch, so run **Reload plugins** after editing `tern/nav`. Run `tern --version` on each machine; the mirror tracks the published docs, which may lead or lag a build.

- Plugins: `tern plugin dir|list|link DIR|unlink ID|install SRC|remove ID|reload|types DIR` act on the machine you run them on.

- `tern/nav` is the window plugin behind `ctrl+h/j/k/l` and moves pane focus only (`plugin.nav.left`, `down`, `up`, `right`, bound in `keys.json`); `just tern-keys` links it before merging (`just tern-plugin` alone links it). nvim's split-edge handoff lives in `nvim/.config/nvim/lua/plugins/vim-tmux-navigator.lua`.

- Verified on 0.9.60: `tern plugin reload` and **Reload plugins** log `settings loaded` but apply neither the keybinds nor anything else from `settings.json`, and the window keeps the keymap it started with; Tern does not watch `settings.json` either. Only **Reload settings** (`reload_config`, `ctrl+a>r`) or a restart applies it. So `window.luau` runs `cx:action("reload_config")` once each time the plugin loads (it does not load the plugins again), and `just tern-keys` ends with a plugin reload. A chord that still runs an old action, or a theme or tab width that did not change, means settings were not reloaded.

- `just tern-zip` writes `tern-plugins.zip` in the repo root with the `nav`, `workspace`, `extrakto` and `review` folders, for an iPhone client; unpack it in the Files app under On My iPhone › Tern › Plugins.

- Apply edits: **Reload settings** (`reload_config`), **Reload plugins** (`reload_plugins`), or `tern plugin reload`.
