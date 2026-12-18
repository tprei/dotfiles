#!/usr/bin/env bash
set -euo pipefail

omp_version="${1:?usage: agent-toolchain.sh <omp-version>}"
bun_version="bun-v1.4.5"
uv_version="0.13.7"

[[ "$(id -un)" == "agent" ]] || { echo "run as agent" >&2; exit 1; }
cd "$HOME"
mkdir -p "$HOME/.local/bin"

if [[ ! -x "$HOME/.bun/bin/bun" ]]; then
    curl -fsSL https://bun.sh/install | bash -s -- "$bun_version" >/dev/null
fi
export PATH="$HOME/.local/bin:$HOME/.bun/bin:/usr/local/bin:/usr/bin:/bin"

if ! command -v omp >/dev/null || [[ "$(omp --version)" != "omp/$omp_version" ]]; then
    bun install -g "@oh-my-pi/pi-coding-agent@$omp_version" >/dev/null
fi
ln -sf "$HOME/.bun/bin/omp" "$HOME/.local/bin/omp"

if [[ "$("$HOME/.local/bin/uv" --version 2>/dev/null)" != "uv $uv_version"* ]]; then
    curl -LsSf "https://astral.sh/uv/$uv_version/install.sh" | env UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh >/dev/null 2>&1
fi

units="$HOME/.config/systemd/user"
mkdir -p "$units"
cat > "$units/tern-daemon.service" <<'UNIT'
[Unit]
Description=Tern session daemon for ticket sessions
StartLimitIntervalSec=0

[Service]
ExecStartPre=/usr/bin/install -d -m 0700 %t/tern
ExecStart=/usr/local/lib/linear-agents/bin/tern daemon --socket %t/tern/daemon.sock
Restart=always
RestartSec=1

[Install]
WantedBy=default.target
UNIT
tern_listen="$(tailscale ip -4 2>/dev/null | head -1)"
if [[ -s "$HOME/.config/tern/authorized_keys" && -n "$tern_listen" ]]; then
    cat > "$units/tern-remote.service" <<UNIT
[Unit]
Description=Tern remote access to ticket sessions
After=tern-daemon.service
StartLimitIntervalSec=0

[Service]
ExecStart=/usr/local/lib/linear-agents/bin/tern remote serve --user --state-dir $HOME/.config/tern --listen $tern_listen:8377 --relay none --authorized-keys $HOME/.config/tern/authorized_keys
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT
fi
XDG_RUNTIME_DIR="/run/user/$(id -u)" systemctl --user daemon-reload
XDG_RUNTIME_DIR="/run/user/$(id -u)" systemctl --user enable --now tern-daemon.service >/dev/null
if [[ -f "$units/tern-remote.service" ]]; then
    XDG_RUNTIME_DIR="/run/user/$(id -u)" systemctl --user enable --now tern-remote.service >/dev/null
fi

printf 'omp %s, bun %s, %s, tern %s\n' "$(omp --version)" "$(bun --version)" "$(uv --version)" "$(/usr/local/lib/linear-agents/bin/tern --version)"
