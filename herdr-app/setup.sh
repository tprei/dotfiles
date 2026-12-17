#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 [link|reload]" >&2
  exit 2
}

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app_home="${HERDR_APP_HOME:-$HOME/.config/herdr-app}"

entries() {
  local path
  cd "$src"
  for path in keys.json settings.json programs.json AGENTS.local.md themes bufo layouts/*.json layouts/*.svg mods/*/; do
    [[ -e "$path" ]] && printf '%s\n' "${path%/}"
  done
}

link() {
  local entry="$1" target="$src/$1" dst="$app_home/$1"
  [[ "$(readlink "$dst" 2>/dev/null)" != "$target" ]] || return 0
  if [[ -e "$dst" || -L "$dst" ]]; then
    mv "$dst" "$dst.pre-dotfiles-$(date +%Y%m%d%H%M%S)"
    echo "Backed up $dst"
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$target" "$dst"
  echo "Linked $dst"
}

reload() {
  local dst="$app_home/$1"
  [[ -L "$dst" ]] && touch -h "$dst"
}

case "${1:-link}" in
  link) action="link" ;;
  reload) action="reload" ;;
  *) usage ;;
esac

while IFS= read -r entry; do
  "$action" "$entry"
done < <(entries)
