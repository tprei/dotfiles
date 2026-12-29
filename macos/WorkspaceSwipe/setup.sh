#!/usr/bin/env bash
set -euo pipefail

label="dev.thiago.workspaceswipe"
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app="$HOME/Applications/WorkspaceSwipe.app"
agent="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
macos_swipe_off=0
macos_swipe_on=2

stop() {
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout --wait "$domain/$label"
  fi
}

set_macos_swipe() {
  defaults write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture -int "$1"
  defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerHorizSwipeGesture -int "$1"
  defaults -currentHost write -g com.apple.trackpad.threeFingerHorizSwipeGesture -int "$1"
  /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
}

install_app() {
  local identity binary
  identity="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
  if [[ -z "$identity" ]]; then
    echo "no Apple Development certificate: add one in Xcode > Settings > Accounts, or macOS drops the Input Monitoring grant on every rebuild" >&2
    exit 1
  fi
  swift build --package-path "$src" -c release --product WorkspaceSwipe
  binary="$(swift build --package-path "$src" -c release --show-bin-path)/WorkspaceSwipe"
  stop
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$(dirname "$agent")"
  cp "$binary" "$app/Contents/MacOS/WorkspaceSwipe"
  cp "$src/Info.plist" "$app/Contents/Info.plist"
  codesign --force --sign "$identity" "$app"
  cp "$src/$label.plist" "$agent"
  launchctl bootstrap "$domain" "$agent"
  set_macos_swipe "$macos_swipe_off"
  echo "installed $app"
  echo "allow Workspace Swipe in System Settings > Privacy & Security > Input Monitoring"
}

uninstall_app() {
  stop
  rm -rf "$app" "$agent"
  set_macos_swipe "$macos_swipe_on"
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
