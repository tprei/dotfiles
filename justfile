set shell := ["bash", "-euo", "pipefail", "-c"]

home := env_var("HOME")
packages := "aerospace alacritty borders claude codex ghostty herdr karabiner nvim omp pi sketchybar starship tmux tools vim zsh"

_default:
    @{{ just_executable() }} --list --unsorted

# Dry-run stow for one package, or every package when PKG is omitted.
stow-check pkg="":
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for pkg in {{ if pkg == "" { packages } else { pkg } }}; do
        echo "== $pkg"
        stow -n -v -t ~ "$pkg"
    done

# Link one package, or every package when PKG is omitted. stow refuses to link over a real file.
stow pkg="":
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for pkg in {{ if pkg == "" { packages } else { pkg } }}; do
        echo "== $pkg"
        stow -n -t ~ "$pkg"
        stow -v -t ~ "$pkg"
    done

unstow pkg:
    cd "{{ justfile_directory() }}" && stow -D -v -t ~ "{{ pkg }}"

# Link the Herdr desktop app's keys, settings, theme, layout, bufos, and mods into ~/.config/herdr-app one entry at a time, since the app writes its socket and data there; `reload` makes the running app pick up edits.
[macos]
herdr-app action="link":
    herdr-app/setup.sh {{ action }}

# Build the usage panel behind SketchyBar's usage item, install it in ~/Applications, and start it at login; `uninstall` removes it.
[macos]
usage-bar action="install":
    macos/UsageBar/setup.sh {{ action }}

# Build the helper that switches AeroSpace workspaces on a three-finger swipe, install it in ~/Applications, start it at login, and turn off macOS's own three-finger swipe between Spaces; `uninstall` reverses all of it.
[macos]
workspace-swipe action="install":
    macos/WorkspaceSwipe/setup.sh {{ action }}

# Merge tern/keys.json into Tern's settings.json, after linking the plugins its binds call, then reload Tern's plugins. Tern rewrites settings.json whole on every preference change, so it can't be stowed. From WSL it also installs tern/wsl-pane.cmd and makes it the shell Windows Tern starts panes with.
tern-keys: tern-plugin
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -n "${TERN_CONFIG_DIR:-}" ]]; then
        dir="$TERN_CONFIG_DIR"
    elif [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
        dir="$(wslpath "$(cmd.exe /c 'echo %APPDATA%' 2>/dev/null | tr -d '\r')")/Tern"
    elif [[ "$(uname -s)" == Darwin ]]; then
        dir="$HOME/Library/Application Support/Tern"
    else
        dir="${XDG_CONFIG_HOME:-$HOME/.config}/tern"
    fi
    settings="$dir/settings.json"
    mkdir -p "$dir"
    [[ -f "$settings" ]] || echo '{}' > "$settings"
    if [[ -n "${WSL_DISTRO_NAME:-}" && -z "${TERN_CONFIG_DIR:-}" ]]; then
        cp "{{ justfile_directory() }}/tern/wsl-pane.cmd" "$dir/wsl-pane.cmd"
        shell="$(jq -n --arg shell "$(wslpath -w "$dir/wsl-pane.cmd")" '{shell: $shell}')"
        reload=(tern.exe plugin reload)
    else
        shell='{}'
        reload=(tern plugin reload)
    fi
    jq -s --argjson shell "$shell" '.[0] + .[1] + $shell' "$settings" "{{ justfile_directory() }}/tern/keys.json" > "$settings.keys-tmp"
    mv "$settings.keys-tmp" "$settings"
    set +e
    output="$("${reload[@]}" 2>&1)"
    set -e
    if [[ "$output" == *"no daemon running"* ]]; then
        echo "merged tern/keys.json into $settings; Tern is not running, so it applies at the next start"
    else
        echo "merged tern/keys.json into $settings and reloaded Tern's plugins; the workspace plugin then reloads settings"
    fi

# Link the Tern plugins (tern/nav, tern/workspace, tern/review, tern/tell) into Tern's plugins folder on the machine that shows the window, and unlink the old extrakto plugin, now part of workspace. From WSL (unless TERN_CONFIG_DIR is set) it copies them into Windows Tern instead: run it again after editing one.
tern-plugin:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -n "${WSL_DISTRO_NAME:-}" && -z "${TERN_CONFIG_DIR:-}" ]]; then
        tern=tern.exe
        plugins="$(wslpath "$(tern.exe plugin dir | tr -d '\r')")"
    else
        tern=tern
        plugins="$(tern plugin dir)"
    fi
    if [[ -f "$plugins/extrakto.path" ]]; then
        "$tern" plugin unlink extrakto
    fi
    for plugin in nav workspace review tell; do
        src="{{ justfile_directory() }}/tern/$plugin"
        if [[ "$tern" == tern.exe ]]; then
            if [[ -f "$plugins/$plugin.path" ]]; then
                tern.exe plugin unlink "$plugin"
            fi
            rsync -rt --delete --exclude __pycache__ --exclude .ruff_cache "$src/" "$plugins/$plugin/"
        else
            tern plugin link "$src"
        fi
    done
    if [[ "$tern" == tern.exe ]]; then
        tern.exe plugin reload
    fi

# Copy the review block (tern/review) to a remote Tern host over SSH, so "Review changes" works on its terminals; reloads every attached host's plugins.
tern-review-host address:
    #!/usr/bin/env bash
    set -euo pipefail
    target="{{ address }}"
    target="${target%:*}"
    rsync -a --delete "{{ justfile_directory() }}/tern/review/" "$target:.config/tern/plugins/review/"
    if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
        tern.exe plugin reload
    else
        tern plugin reload
    fi

# Link tern-omp-fork into ~/.local/bin on a machine that runs panes.
tern-host:
    #!/usr/bin/env bash
    set -euo pipefail
    src="{{ justfile_directory() }}/tools/.local/bin/tern-omp-fork"
    bin="$HOME/.local/bin"
    dst="$bin/tern-omp-fork"
    mkdir -p "$bin"
    if [[ ! -e "$dst" && ! -L "$dst" ]]; then
        rel="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$src" "$bin")"
        ln -s "$rel" "$dst"
    fi
    [[ "$dst" -ef "$src" ]] || { echo "$dst exists and is not a link to $src; move it aside to link tern-omp-fork" >&2; exit 1; }

# Zip the Tern plugins (nav, workspace) for an iPhone client; unpack it in the Files app under On My iPhone › Tern › Plugins.
tern-zip out="tern-plugins.zip":
    #!/usr/bin/env bash
    set -euo pipefail
    out="$(python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "{{ out }}")"
    cd "{{ justfile_directory() }}/tern"
    python3 -m zipfile -c "$out" nav workspace
    echo "wrote $out"

# Deploy the Windows keyboard layer, Caps+F helper, GlazeWM config, and Zebar workspace pack from WSL.
windows-keyboard:
    #!/usr/bin/env bash
    set -euo pipefail
    win() { wslpath "$(cmd.exe /c "echo $1" 2>/dev/null | tr -d '\r')"; }
    startup="$(win '%APPDATA%')/Microsoft/Windows/Start Menu/Programs/Startup"
    glaze="$(win '%USERPROFILE%')/.glzr/glazewm"
    zebar_pack="$(win '%USERPROFILE%')/.glzr/zebar/workspaces"
    helpers="$(win '%APPDATA%')/dotfiles"
    glazewm="$(win '%ProgramFiles%')/glzr.io/GlazeWM/cli/glazewm.exe"
    zebar_exe="$(win '%ProgramFiles%')/glzr.io/Zebar/zebar.exe"
    if [[ ! -x "$glazewm" ]]; then
        echo "Install GlazeWM with winget install glzr-io.glazewm first." >&2
        exit 1
    fi
    if [[ ! -x "$zebar_exe" ]]; then
        echo "Install Zebar with winget install glzr-io.zebar first." >&2
        exit 1
    fi
    mkdir -p "$glaze" "$helpers" "$zebar_pack"
    cp "{{ justfile_directory() }}/windows/omp-fork.ps1" "$helpers/omp-fork.ps1"
    cp "{{ justfile_directory() }}/windows/workspace-icon.ps1" "$helpers/workspace-icon.ps1"
    cp "{{ justfile_directory() }}/windows/glazewm.yaml" "$glaze/config.yaml"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/index.html" "$zebar_pack/index.html"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/workspace.js" "$zebar_pack/workspace.js"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/zpack.json" "$zebar_pack/zpack.json"
    cp "{{ justfile_directory() }}/windows/keyboard.ahk" "$startup/keyboard.ahk"
    if powershell.exe -NoProfile -Command "if (!(Get-Process glazewm -ErrorAction SilentlyContinue)) { exit 1 }"; then "$glazewm" command wm-reload-config; fi
    powershell.exe -NoProfile -Command "Start-Process -FilePath '$(wslpath -w "$startup/keyboard.ahk")'"
    echo "installed keyboard.ahk into Startup, GlazeWM config into $glaze, and the Zebar workspaces pack into $zebar_pack"

# Read the Sofle's live keymap over USB through ZMK Studio (read-only) into keyboard/sofle/sofle.keymap and redraw the diagram. WSL only; connect the left half by cable.
sofle-dump:
    #!/usr/bin/env bash
    set -euo pipefail
    bun install --frozen-lockfile --cwd keyboard/sofle/tool
    bun keyboard/sofle/tool/src/cli.ts dump
    {{ just_executable() }} sofle-draw

# Show the bindings where the Sofle over USB differs from keyboard/sofle/sofle.keymap (or --file PATH). Read-only; exits 1 when they differ, 2 on an error. WSL only.
[positional-arguments]
sofle-diff *args:
    #!/usr/bin/env bash
    set -euo pipefail
    bun install --frozen-lockfile --cwd keyboard/sofle/tool
    bun keyboard/sofle/tool/src/cli.ts diff "$@"

# Dry-run keyboard/sofle/sofle.keymap (or --file PATH) against the Sofle over USB. Without --yes it only prints the changes; with --yes it writes and saves the changed bindings to the keyboard, then redraws the diagram from sofle.keymap. After --yes with --file, run sofle-dump to record the keyboard. WSL only.
[positional-arguments]
sofle-apply *args:
    #!/usr/bin/env bash
    set -euo pipefail
    bun install --frozen-lockfile --cwd keyboard/sofle/tool
    bun keyboard/sofle/tool/src/cli.ts apply "$@"
    for arg in "$@"; do
        if [[ $arg == --yes ]]; then
            {{ just_executable() }} sofle-draw
            break
        fi
    done

# Redraw keyboard/sofle/diagrams/sofle.svg from keyboard/sofle/sofle.keymap with keymap-drawer 0.23.0.
sofle-draw:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p keyboard/sofle/diagrams
    uvx --from keymap-drawer==0.23.0 keymap parse -z keyboard/sofle/sofle.keymap | uvx --from keymap-drawer==0.23.0 keymap draw -z sofle -o keyboard/sofle/diagrams/sofle.svg -

# Open raycast/settings.json in Raycast's Import Settings & Data, which overwrites Raycast's settings and hotkeys with it. Raycast reads an unencrypted .rayconfig as gzipped JSON.
raycast-import:
    #!/usr/bin/env bash
    set -euo pipefail
    out="${TMPDIR:-/tmp}/dotfiles-raycast.rayconfig"
    jq -c . "{{ justfile_directory() }}/raycast/settings.json" | gzip -n > "$out"
    open -a Raycast "$out"
    echo "opened $out in Raycast; confirm the import there"

# Rebuild raycast/settings.json from a Raycast export (Export Settings & Data, Settings only): preferences plus every command with a hotkey.
raycast-capture export:
    #!/usr/bin/env bash
    set -euo pipefail
    read -rsp "Export passphrase: " pass
    echo
    settings="{{ justfile_directory() }}/raycast/settings.json"
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    openssl enc -d -aes-256-cbc -nosalt -md sha256 -pass fd:3 -in "{{ export }}" 3<<<"$pass" \
        | tail -c +17 | gunzip \
        | jq --indent 2 '{raycast_version, builtin_package_raycastPreferences, builtin_package_rootSearch: {provider_schemaVersion: .builtin_package_rootSearch.provider_schemaVersion, rootSearch: ([.builtin_package_rootSearch.rootSearch[] | select(.hotkey) | {key, hotkey, type}] | sort_by(.key))}}' \
        > "$tmp"
    mv "$tmp" "$settings"
    echo "wrote $settings"

# Prove the omp package is linked into $HOME and not shadowed by real files.
omp-verify:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    stow -n -v -t ~ omp
    target=$(readlink -f ~/.omp/agent/config.yml)
    case "$target" in
        "{{ justfile_directory() }}"/omp/*) echo "config.yml -> $target" ;;
        *) echo "drift: ~/.omp/agent/config.yml resolves to $target" >&2; exit 1 ;;
    esac
    find ~/.omp -maxdepth 4 -type l | sort

# Parse every managed omp config, compile the extensions, and fail on GLM thinking-level drift.
omp-config-check:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    configs=()
    while IFS= read -r f; do configs+=("$f"); done < <(find omp/.omp -name '*.yml' -not -path '*/node_modules/*' | sort)
    uv run --no-project --with pyyaml python -c 'import sys, yaml; [yaml.safe_load(open(p)) for p in sys.argv[1:]]' "${configs[@]}"
    printf 'parsed %d yaml files\n' "${#configs[@]}"
    for ext in omp/.omp/agent/extensions/*.ts; do
        bun build "$ext" --no-bundle >/dev/null
    done
    echo "extensions compile"
    # Level-less `zai/glm-5.3:` keys under retry.fallbackChains name a failing
    # route, so only a populated non-max level is drift.
    drift=0
    git grep -nP 'zai/glm-5\.3(-flash)?:(?!max\b)\w+' -- omp shared && drift=1
    # glm-5.3 replaced glm-5.4; a stale pin in a tracked file is drift.
    git grep -nP 'zai/glm-5\.4' -- omp shared && drift=1
    for agent in shared/agents/*/*.md; do
        grep -qE '^model: zai/glm-5\.(4|3(-flash)?)' "$agent" || continue
        grep -qx 'thinking: max' "$agent" || { grep -Hn '^thinking:' "$agent"; drift=1; }
    done
    if [ "$drift" -ne 0 ]; then
        echo "GLM drift: thinking level off max, or a zai/glm-5.4 pin" >&2
        exit 1
    fi
    echo "GLM thinking levels pinned to max"

# Install or update stock upstream omp from npm.
omp-install:
    bun install -g @oh-my-pi/pi-coding-agent
    omp --version

# Provider usage report across every authenticated backend.
usage:
    tools/.local/bin/codex-usage-check

# Claude Code OAuth window utilization.
usage-claude:
    tools/.local/bin/claude-usage-check

[positional-arguments]
private name:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "usage: just private <name> (letters, digits, underscore, hyphen)" >&2; exit 64; }
    exec "{{ justfile_directory() }}/private/$1/bin/launch"

slop-rules-test:
    uvx --from ast-grep-cli@0.51.4 ast-grep test --config tools/.local/share/slop-rules/sgconfig.yml

# Cache the pinned ruff and shellcheck that omp's post-edit lint runs offline.
lint-tools:
    uvx ruff@0.17.6 --version
    uvx --from shellcheck-py@0.11.0.1 shellcheck --version

# Render the README diagrams in assets/diagrams to PNGs next to their sources. Needs bun and a Chromium that puppeteer can find.
diagrams:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for src in assets/diagrams/*.mmd; do
        bunx -p @mermaid-js/mermaid-cli@11.17.1 mmdc -q -i "$src" -o "${src%.mmd}.png" -w 1000 -s 2 -b '#282828' -c assets/diagrams/mermaid-config.json
    done

scriptable-sign-keygen:
    #!/usr/bin/env bash
    set -euo pipefail
    key="$HOME/.config/omp-usage/scriptable-signing.pem"
    if [[ -e "$key" ]]; then
        echo "exists: $key"
        exit 0
    fi
    install -d -m 700 "$(dirname "$key")"
    umask 077
    openssl genpkey -algorithm ed25519 -out "$key"
    echo "created $key"

scriptable-sign:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    key="$HOME/.config/omp-usage/scriptable-signing.pem"
    if [[ ! -f "$key" ]]; then
        echo "missing $key; run: just scriptable-sign-keygen" >&2
        exit 1
    fi
    signature="$(openssl pkeyutl -sign -rawin -inkey "$key" -in scriptable/omp-usage.js | openssl base64 -A)"
    printf '%s\n' "$signature" > scriptable/omp-usage.js.sig

scriptable-sign-check:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    public_key="$(sed -n 's/^const PUBLIC_KEY = "\(.*\)";$/\1/p' scriptable/omp-usage-loader.js)"
    [[ -n "$public_key" ]] || { echo "PUBLIC_KEY not found in scriptable/omp-usage-loader.js" >&2; exit 1; }
    { printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; printf '%s' "$public_key" | openssl base64 -d -A; } > "$tmp/public.der"
    openssl base64 -d -A -in scriptable/omp-usage.js.sig > "$tmp/signature.bin"
    openssl pkeyutl -verify -rawin -pubin -keyform DER -inkey "$tmp/public.der" -sigfile "$tmp/signature.bin" -in scriptable/omp-usage.js

# Lean CI gate: Python, Bun, and Node tests, ruff, shellcheck, omp config check, and a secret scan of HEAD.
ci:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for dir in tools/tests raycast/tests herdr-app/tests; do
        python3 -m unittest discover -s "$dir" -t "$dir"
    done
    "{{ just_executable() }}" lint-tools
    bun install --frozen-lockfile --cwd omp-tests
    bun test tools/tests keyboard/sofle/tool/test omp-tests
    node --test herdr-app/tests/*.test.mjs
    mapfile -d '' -t tracked < <(git ls-files -z)
    py_files=()
    sh_files=()
    for f in "${tracked[@]}"; do
        case "${f##*/}" in
            *.py) py_files+=("$f") ;;
            *.sh) sh_files+=("$f") ;;
            *.*) ;;
            *)
                [[ -f $f ]] || continue
                first=$(head -n 1 -- "$f" | tr -d '\0')
                if [[ $first =~ ^#!.*[[:space:]/]python[0-9.]*([[:space:]]|$) ]]; then
                    py_files+=("$f")
                elif [[ $first =~ ^#!.*[[:space:]/](ba)?sh([[:space:]]|$) ]]; then
                    sh_files+=("$f")
                fi
                ;;
        esac
    done
    uvx ruff@0.17.6 check --isolated --no-cache --select E4,E7,E9,F "${py_files[@]}"
    uvx mypy@2.4.1 --strict --cache-dir=/dev/null tools/.local/share/off/offload
    uvx --from shellcheck-py@0.11.0.1 shellcheck "${sh_files[@]}"
    {{ just_executable() }} slop-rules-test
    {{ just_executable() }} omp-config-check
    {{ just_executable() }} scriptable-sign-check
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    git archive HEAD | tar -x -C "$tmp"
    gitleaks dir "$tmp" --no-banner --redact

# Install the Sprites CLI, sign in, and pin the Fly org that `off` uses on this machine.
sprites-setup org="":
    #!/usr/bin/env bash
    set -euo pipefail
    rsync --version 2>&1 | head -1 | grep -q '^rsync  version' || { echo "off needs GNU rsync; macOS ships openrsync, fix with: brew install rsync" >&2; exit 1; }
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' || { echo "off needs python 3.11+" >&2; exit 1; }
    command -v sprite >/dev/null || curl -fsSL https://sprites.dev/install.sh | sh
    pinned="$HOME/.config/off/org"
    org="{{ org }}"
    if [[ -z "$org" && -s "$pinned" ]]; then org=$(<"$pinned"); fi
    if [[ -z "$org" ]]; then
        echo "pass the Fly org to use, for example: just sprites-setup personal" >&2
        exit 1
    fi
    sprite org list >/dev/null 2>&1 || sprite login
    sprite list -o "$org" --json >/dev/null 2>&1 || sprite org auth -o "$org"
    sprite list -o "$org" --json >/dev/null
    install -d -m 700 "$HOME/.config/off"
    umask 077
    printf '%s\n' "$org" > "$pinned"
    echo "off uses Sprites org $org"
