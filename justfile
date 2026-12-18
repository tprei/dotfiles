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

# Auto-hide the macOS menu bar so the SketchyBar strip is the only top bar. Takes effect after logging out and back in.
mac-hide-menu-bar:
    defaults write -g _HIHideMenuBar -bool true
    defaults write -g AppleMenuBarVisibleInFullscreen -bool false

# Merge tern/keys.json into Tern's settings.json, after linking the plugins its binds call. Tern rewrites settings.json whole on every preference change, so it can't be stowed.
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
    jq -s '.[0] + .[1]' "$settings" "{{ justfile_directory() }}/tern/keys.json" > "$settings.keys-tmp"
    mv "$settings.keys-tmp" "$settings"
    echo "merged tern/keys.json into $settings; in Tern run Reload plugins, then Reload settings"

# Link the Tern plugins (tern/nav, tern/workspace, tern/extrakto, tern/copymode) into Tern's plugins folder on the machine that shows the window (Windows Tern when run from WSL, unless TERN_CONFIG_DIR is set).
tern-plugin:
    #!/usr/bin/env bash
    set -euo pipefail
    for plugin in nav workspace extrakto copymode; do
        src="{{ justfile_directory() }}/tern/$plugin"
        if [[ -n "${WSL_DISTRO_NAME:-}" && -z "${TERN_CONFIG_DIR:-}" ]]; then
            tern.exe plugin link "$(wslpath -w "$src")"
        else
            tern plugin link "$src"
        fi
    done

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
    for plugin in copymode extrakto; do
        tern plugin link "{{ justfile_directory() }}/tern/$plugin"
    done

# Zip the Tern plugins (nav, workspace, extrakto, copymode) for an iPhone client; unpack it in the Files app under On My iPhone › Tern › Plugins.
tern-zip out="tern-plugins.zip":
    #!/usr/bin/env bash
    set -euo pipefail
    out="$(python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "{{ out }}")"
    cd "{{ justfile_directory() }}/tern"
    python3 -m zipfile -c "$out" nav workspace extrakto copymode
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

# Lean CI gate: Python, Bun, and Node tests, ruff, shellcheck, omp config check, and a secret scan of HEAD.
ci:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for dir in tools/tests tern/extrakto/tests tern/copymode/tests raycast/tests herdr-app/tests; do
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

# Box name for this host. Add one line per machine.
[private]
_linear-agents-box:
    #!/usr/bin/env bash
    set -euo pipefail
    case "$(hostname)" in
        openclaw) echo openclaw ;;
        mini) echo mini ;;
        *) echo "linear-agents: no box for host $(hostname); add it to _linear-agents-box" >&2; exit 1 ;;
    esac

# Once per box, rerunnable: users, packages, Tern for agent, whisper.cpp, and the agent toolchain (omp pinned to yours).
linear-agents-bootstrap:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    box="$(just --quiet _linear-agents-box)"
    src=tools/.local/share/linear-agents
    whisper_model="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["boxes"][sys.argv[2]]["whisper_model"])' "$src/projects.json" "$box")"
    omp_version="$(omp --version)"
    omp_version="${omp_version#omp/}"
    tern_bin="$(readlink -f "$(command -v tern)")"
    sprite_bin="$(readlink -f "$(command -v sprite)")" || { echo "linear-agents: run just sprites-setup <org> first; agent sessions reuse that Sprites login" >&2; exit 1; }
    [ -d "$HOME/.sprites" ] && [ -s "$HOME/.config/off/org" ] || { echo "linear-agents: run just sprites-setup <org> first; agent sessions reuse that Sprites login" >&2; exit 1; }
    id -u linear-worker >/dev/null 2>&1 || sudo useradd --system --shell /usr/sbin/nologin --no-create-home linear-worker
    if [ "$box" = openclaw ]; then
        id -u linear-hub >/dev/null 2>&1 || sudo useradd --system --shell /usr/sbin/nologin --no-create-home linear-hub
    fi
    id -u agent >/dev/null 2>&1 || sudo useradd -m -s /bin/bash agent
    sudo loginctl enable-linger agent
    agent_home="$(getent passwd agent | cut -d: -f6)"
    sudo chmod 0700 "$agent_home"
    for list in /etc/cron.deny /etc/at.deny; do
        sudo grep -qx agent "$list" 2>/dev/null || echo agent | sudo tee -a "$list" >/dev/null
    done
    missing=""
    for pkg in passt unzip cmake g++ ffmpeg git gh nftables rsync; do
        dpkg -s "$pkg" >/dev/null 2>&1 || missing="$missing $pkg"
    done
    if [ -n "$missing" ]; then
        sudo apt-get update -qq
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $missing
    fi
    sudo install -D -m 0755 -o root -g root "$tern_bin" /usr/local/lib/linear-agents/bin/tern
    sudo install -D -m 0755 -o root -g root "$sprite_bin" /usr/local/lib/linear-agents/bin/sprite
    if ! (cd / && sudo -u agent -H sh -c 'test -e "$HOME/.sprites/sprites.json"'); then
        tar -C "$HOME" -cf - .sprites .config/off/org | (cd / && sudo -u agent -H sh -c 'umask 077; tar -C "$HOME" -xf -')
    fi
    if [ -s "$HOME/.config/tern/authorized_keys" ]; then
        (cd / && sudo -u agent -H sh -c 'umask 077; mkdir -p "$HOME/.config/tern"; cat > "$HOME/.config/tern/authorized_keys"') < "$HOME/.config/tern/authorized_keys"
    fi
    sudo bash "$src/whisper-install.sh" "$whisper_model"
    (cd / && sudo -u agent -H bash -s -- "$omp_version") < "$src/agent-toolchain.sh"
    echo "linear-agents: bootstrap done on $box"

# Copies the package to /opt, installs egress rules, sudo rule, AppArmor profile and units, then starts them.
linear-agents-setup:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    box="$(just --quiet _linear-agents-box)"
    src=tools/.local/share/linear-agents
    for user in agent linear-worker; do
        id -u "$user" >/dev/null 2>&1 || { echo "linear-agents: user $user is missing; run just linear-agents-bootstrap first" >&2; exit 1; }
    done
    credentials=(/etc/linear-agents/worker-credentials.json)
    if [ "$box" = openclaw ]; then
        id -u linear-hub >/dev/null 2>&1 || { echo "linear-agents: user linear-hub is missing; run just linear-agents-bootstrap first" >&2; exit 1; }
        credentials+=(/etc/linear-agents/hub-credentials.json)
    fi
    for file in "${credentials[@]}"; do
        sudo test -s "$file" || { echo "linear-agents: $file is missing; write it (root, 0600) before setup" >&2; exit 1; }
    done
    github_identity="$(cd / && sudo -u agent -H gh api user -q '"\(.login)\t\(.id)+\(.login)@users.noreply.github.com"')" || { echo "linear-agents: agent has no GitHub login; run: sudo -u agent -H gh auth login --with-token" >&2; exit 1; }
    (cd / && sudo -u agent -H gh auth setup-git)
    (cd / && sudo -u agent -H git config --global user.name "${github_identity%%$'\t'*}")
    (cd / && sudo -u agent -H git config --global user.email "${github_identity##*$'\t'}")
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT
    tar --exclude=__pycache__ --exclude=.ruff_cache --exclude=.mypy_cache -C "$src" -cf - . | tar -C "$stage" -xf -
    sudo rm -rf /opt/linear-agents
    sudo cp -r "$stage" /opt/linear-agents
    sudo find /opt/linear-agents -type d -exec chmod 0755 {} +
    sudo find /opt/linear-agents -type f -exec chmod 0644 {} +
    sudo find /opt/linear-agents/bin -type f -exec chmod 0755 {} +
    off_stage="$(mktemp -d)"
    install -d "$off_stage/bin" "$off_stage/share"
    install -m 0755 tools/.local/bin/off "$off_stage/bin/off"
    tar --exclude=__pycache__ -C tools/.local/share -cf - off | tar -C "$off_stage/share" -xf -
    sudo rm -rf /usr/local/lib/linear-agents/off
    sudo install -d -m 0755 -o root -g root /usr/local/lib/linear-agents/bin
    sudo cp -r "$off_stage" /usr/local/lib/linear-agents/off
    rm -rf "$off_stage"
    sudo chown -R root:root /usr/local/lib/linear-agents/off
    sudo chmod -R u=rwX,go=rX /usr/local/lib/linear-agents/off
    sudo ln -sfn ../off/bin/off /usr/local/lib/linear-agents/bin/off
    sudo install -d -m 0755 -o root -g root /etc/linear-agents
    sudo install -m 0644 -o root -g root /opt/linear-agents/projects.json /etc/linear-agents/projects.json
    sudo install -d -m 2750 -o linear-worker -g agent /var/lib/linear-agents-in
    if [ -d /sys/kernel/security/apparmor ] && [ "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
        sudo install -m 0644 -o root -g root /opt/linear-agents/apparmor/linear-agents-pasta /etc/apparmor.d/linear-agents-pasta
        sudo apparmor_parser -r /etc/apparmor.d/linear-agents-pasta
    fi
    resolvers="$(awk '$1 == "nameserver" && $2 ~ /^[0-9.]+$/ && $2 !~ /^127\./ { print $2 }' /etc/resolv.conf | paste -sd, - | sed 's/,/, /g')"
    if [ -n "$resolvers" ]; then
        sed "s/@RESOLVERS@/$resolvers/" /opt/linear-agents/nftables/agent-egress.nft.in > "$stage/agent-egress.nft"
    else
        sed '/@RESOLVERS@/d' /opt/linear-agents/nftables/agent-egress.nft.in > "$stage/agent-egress.nft"
    fi
    sudo nft -c -f "$stage/agent-egress.nft"
    sudo install -m 0644 -o root -g root "$stage/agent-egress.nft" /etc/linear-agents/agent-egress.nft
    visudo -cf /opt/linear-agents/sudoers/linear-agents
    sudo install -m 0440 -o root -g root /opt/linear-agents/sudoers/linear-agents /etc/sudoers.d/linear-agents
    project="$(python3 -c 'import json, sys; print(next(iter(json.load(open(sys.argv[1]))["projects"])))' "$src/projects.json")"
    for name in config.yml models.yml keybindings.yml PERSONALITY.md APPEND_SYSTEM.md agents rules skills extensions; do
        real="$(readlink -f "omp/.omp/agent/$name")"
        tar -C "$(dirname "$real")" --transform "s|^$(basename "$real")|$name|S" -rf "$stage/omp-agent.tar" "$(basename "$real")"
    done
    (cd / && sudo -u agent -H /opt/linear-agents/bin/agent-sandbox "$project" sh -c 'umask 077; mkdir -p "$HOME/.omp/agent" && cd "$HOME/.omp/agent" && rm -rf agents rules skills extensions && tar -xf -') < "$stage/omp-agent.tar"
    just --dry-run lint-tools 2>&1 | (cd / && sudo -u agent -H /opt/linear-agents/bin/agent-sandbox "$project" sh -e) >/dev/null
    if [ "$box" = openclaw ]; then
        memory=320M
    else
        memory=768M
    fi
    agent_unit="user@$(id -u agent).service"
    sudo install -d -m 0755 -o root -g root "/etc/systemd/system/$agent_unit.d"
    printf '[Unit]\nRequires=linear-agent-egress.service\nAfter=linear-agent-egress.service\n' | sudo tee "/etc/systemd/system/$agent_unit.d/linear-agents.conf" >/dev/null
    sudo install -d -m 0755 -o root -g root /etc/systemd/system/linear-agent-worker.service.d
    printf '[Service]\nEnvironment=LINEAR_AGENTS_BOX=%s\nMemoryMax=%s\n' "$box" "$memory" | sudo tee /etc/systemd/system/linear-agent-worker.service.d/box.conf >/dev/null
    for unit in linear-agent-egress.service linear-agent-worker.service linear-agent-hub.service; do
        sudo install -m 0644 -o root -g root "/opt/linear-agents/systemd/$unit" "/etc/systemd/system/$unit"
    done
    sudo systemctl daemon-reload
    sudo systemctl enable linear-agent-egress.service linear-agent-worker.service
    sudo systemctl reload-or-restart linear-agent-egress.service
    sudo systemctl restart linear-agent-worker.service
    if [ "$box" = openclaw ]; then
        sudo systemctl enable linear-agent-hub.service
        sudo systemctl restart linear-agent-hub.service
        sudo tailscale serve --bg --https=8445 http://127.0.0.1:3391
        sudo tailscale funnel --bg --https=10000 http://127.0.0.1:3390
    fi
    echo "linear-agents: setup done on $box"
