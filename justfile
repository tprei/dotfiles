set shell := ["bash", "-euo", "pipefail", "-c"]

home := env_var("HOME")
omp_src := env_var_or_default("OMP_SRC", home / ".worktrees/oh-my-pi-main-driver-no-agy-v19.2.1")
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

# Auto-hide the macOS menu bar so the SketchyBar strip is the only top bar. Takes effect after logging out and back in.
mac-hide-menu-bar:
    defaults write -g _HIHideMenuBar -bool true
    defaults write -g AppleMenuBarVisibleInFullscreen -bool false

# Merge tern/keys.json into Tern's settings.json, after linking the plugins its binds call. Tern rewrites settings.json whole on every preference change, so it can't be stowed.
tern-keys: tern-plugin
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
        dir="$(wslpath "$(cmd.exe /c 'echo %APPDATA%' 2>/dev/null | tr -d '\r')")/Tern"
    elif [[ "$(uname -s)" == Darwin ]]; then
        dir="$HOME/Library/Application Support/Tern"
    else
        dir="${XDG_CONFIG_HOME:-$HOME/.config}/tern"
    fi
    dir="${TERN_CONFIG_DIR:-$dir}"
    settings="$dir/settings.json"
    mkdir -p "$dir"
    [[ -f "$settings" ]] || echo '{}' > "$settings"
    jq -s '.[0] + .[1]' "$settings" "{{ justfile_directory() }}/tern/keys.json" > "$settings.keys-tmp"
    mv "$settings.keys-tmp" "$settings"
    echo "merged tern/keys.json into $settings; run Reload settings in Tern"

# Link the Tern plugins (tern/nav, tern/extrakto, tern/copymode) into Tern's plugins folder on the machine that shows the window (Windows Tern when run from WSL).
tern-plugin:
    #!/usr/bin/env bash
    set -euo pipefail
    for plugin in nav extrakto copymode; do
        src="{{ justfile_directory() }}/tern/$plugin"
        if [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
            tern.exe plugin link "$(wslpath -w "$src")"
        else
            tern plugin link "$src"
        fi
    done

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
    cp "{{ justfile_directory() }}/windows/glazewm.yaml" "$glaze/config.yaml"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/index.html" "$zebar_pack/index.html"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/workspace.js" "$zebar_pack/workspace.js"
    cp "{{ justfile_directory() }}/windows/zebar/workspaces/zpack.json" "$zebar_pack/zpack.json"
    cp "{{ justfile_directory() }}/windows/keyboard.ahk" "$startup/keyboard.ahk"
    if powershell.exe -NoProfile -Command "if (!(Get-Process glazewm -ErrorAction SilentlyContinue)) { exit 1 }"; then "$glazewm" command wm-reload-config; fi
    powershell.exe -NoProfile -Command "Start-Process -FilePath '$(wslpath -w "$startup/keyboard.ahk")'"
    echo "installed keyboard.ahk into Startup, GlazeWM config into $glaze, and the Zebar workspaces pack into $zebar_pack"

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

# Bootstrap the pinned omp source when missing, apply the patches, rebuild, and relink every omp launcher.
omp-rebuild:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    src="{{ omp_src }}"
    if [ -d "$src" ] && [ -n "$(ls -A "$src")" ] && [ ! -e "$src/.git" ]; then
        echo "refusing to bootstrap into nonempty $src without a .git dir" >&2
        exit 1
    fi
    if [ ! -e "$src/.git" ]; then
        tarball=$(sed -n 's/^Tarball: //p' omp-runtime/PIN)
        message=$(sed -n 's/^Baseline commit message: //p' omp-runtime/PIN)
        mkdir -p "$src"
        curl --fail --location "$tarball" | tar -xz -C "$src" --strip-components=1
        git -C "$src" init -b main-driver-no-agy >/dev/null
        git -C "$src" add -A
        git -C "$src" commit -q -m "$message"
        git -C "$src" tag omp-baseline
        echo "bootstrapped $src from $(sed -n 's/^Release: //p' omp-runtime/PIN)"
    fi
    if [ "$(git -C "$src" rev-parse omp-baseline)" = "$(git -C "$src" rev-parse HEAD)" ]; then
        git -C "$src" am "$PWD"/omp-runtime/[0-9][0-9][0-9][0-9]-*.patch
    fi
    git -C "$src" log --oneline -1
    bun --cwd="$src" install --frozen-lockfile
    version=$(sed -n 's/^Release: v//p' omp-runtime/PIN)
    tag="$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m | sed 's/x86_64/x64/;s/aarch64/arm64/')"
    natives_tmp=$(mktemp -d)
    trap 'rm -rf "$natives_tmp"' EXIT
    curl --fail --location "https://registry.npmjs.org/@oh-my-pi/pi-natives-$tag/-/pi-natives-$tag-$version.tgz" \
        | tar -xz -C "$natives_tmp"
    cp "$natives_tmp"/package/pi_natives."$tag"*.node "$src/packages/natives/native/"
    sh "$src/scripts/link-omp.sh"
    wrapper=$(readlink -f "$src/packages/coding-agent/scripts/omp")
    for bin in "$HOME/.bun/bin" "$HOME/.local/bin"; do
        if [ -e "$bin/omp" ] && [ "$(readlink -f "$bin/omp")" != "$wrapper" ]; then
            ln -sfn "$wrapper" "$bin/omp"
            echo "linked $bin/omp -> $wrapper"
        fi
    done
    live=$(command -v omp)
    resolved=$(readlink -f "$live")
    case "$resolved" in
        "$src"/*) echo "omp ($live) -> $resolved" ;;
        *) echo "drift: $live resolves to $resolved, expected under $src" >&2; exit 1 ;;
    esac
    "$live" --version
    echo "restart open omp sessions to load the rebuilt runtime"

# Regenerate omp-runtime/*.patch from the source commits above the omp-baseline tag.
omp-runtime-export:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    rm -f omp-runtime/[0-9][0-9][0-9][0-9]-*.patch
    git -C "{{ omp_src }}" format-patch --no-signature --full-index --filename-max-length=100 omp-baseline..HEAD \
        -o "{{ justfile_directory() }}/omp-runtime"
    {{ just_executable() }} omp-runtime-check

# Fail when the versioned patches drift from the source checkout or from PIN.
omp-runtime-check:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    [ -e "{{ omp_src }}/.git" ] || { echo "no omp source at {{ omp_src }}; run: just omp-rebuild" >&2; exit 1; }
    git -C "{{ omp_src }}" rev-parse omp-baseline >/dev/null 2>&1 || {
        echo "no omp-baseline tag in {{ omp_src }}; run: just omp-rebuild" >&2
        exit 1
    }
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    git -C "{{ omp_src }}" format-patch --no-signature --full-index --filename-max-length=100 omp-baseline..HEAD -o "$tmp" >/dev/null
    strip_sha() { sed 's/^From [0-9a-f]\{40\} Mon Sep 17 00:00:00 2001$/From <commit>/' "$1"; }
    for generated in "$tmp"/*.patch; do
        name=$(basename "$generated")
        test -f "omp-runtime/$name" || { echo "untracked patch file: $name" >&2; exit 1; }
        diff -u <(strip_sha "omp-runtime/$name") <(strip_sha "$generated")
    done
    for patch in omp-runtime/[0-9][0-9][0-9][0-9]-*.patch; do
        name=$(basename "$patch")
        test -f "$tmp/$name" || { echo "stale patch file: $name" >&2; exit 1; }
        grep -qF "Patch file: $name" omp-runtime/PIN || { echo "PIN does not list $name" >&2; exit 1; }
    done
    while read -r name; do
        test -f "omp-runtime/$name" || { echo "PIN lists missing patch: $name" >&2; exit 1; }
    done < <(awk '/^Patch file: /{print $3}' omp-runtime/PIN)
    echo "patches match source and PIN"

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

# Lean CI gate: Python and Bun tests, ruff, shellcheck, omp config check, and a secret scan of HEAD.
ci:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{ justfile_directory() }}"
    for dir in tools/tests tern/extrakto/tests tern/copymode/tests raycast/tests; do
        python3 -m unittest discover -s "$dir" -t "$dir"
    done
    bun test tools/tests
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
