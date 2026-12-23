#!/usr/bin/env bash
set -euo pipefail

label="dev.thiago.usagebar"
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app="$HOME/Applications/UsageBar.app"
agent="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"

stop() {
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout --wait "$domain/$label"
  fi
}

install_app() {
  swift build --package-path "$src" -c release --product UsageBar
  local binary
  binary="$(swift build --package-path "$src" -c release --show-bin-path)/UsageBar"
  stop
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$(dirname "$agent")"
  cp "$binary" "$app/Contents/MacOS/UsageBar"
  cp "$src/Info.plist" "$app/Contents/Info.plist"
  cp "$src/Resources/"*.png "$app/Contents/Resources/"
  codesign --force --sign - "$app"
  cp "$src/$label.plist" "$agent"
  launchctl bootstrap "$domain" "$agent"
  echo "installed $app"
}

uninstall_app() {
  stop
  rm -rf "$app" "$agent"
  echo "removed $app"
}

case "${1:-install}" in
  install) install_app ;;
  uninstall) uninstall_app ;;
  *)
    echo "usage: $0 [install|uninstall]" >&2
    exit 2
    ;;
esac
