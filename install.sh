#!/bin/bash
# Mdroid installer — mirror and control your Android phone from your Mac.
#
#   curl -fsSL https://raw.githubusercontent.com/h-thavy/mdroid/main/install.sh | bash
#
# Installs Mdroid.app into /Applications (or ~/Applications) and makes sure adb is available.
# Uninstall: curl -fsSL https://raw.githubusercontent.com/h-thavy/mdroid/main/install.sh | bash -s -- --uninstall
set -euo pipefail

REPO="h-thavy/mdroid"
APP_NAME="Mdroid.app"
SUPPORT_DIR="$HOME/Library/Application Support/Mdroid"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
fail() { printf '\033[31mError:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "Mdroid runs on macOS only."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || fail "Mdroid needs macOS 14 (Sonoma) or newer. You have $(sw_vers -productVersion)."

if [ "${1:-}" = "--uninstall" ]; then
  bold "Uninstalling Mdroid"
  pkill -x Mdroid 2>/dev/null || true
  rm -rf "/Applications/$APP_NAME" "$HOME/Applications/$APP_NAME" "$SUPPORT_DIR"
  defaults delete dev.mdroid.app >/dev/null 2>&1 || true
  info "Done. (adb was left installed.)"
  exit 0
fi

bold "Installing Mdroid"

# 1. adb -----------------------------------------------------------------------
find_adb() {
  for p in "$(command -v adb 2>/dev/null || true)" /opt/homebrew/bin/adb /usr/local/bin/adb \
           "$HOME/Library/Android/sdk/platform-tools/adb" "$SUPPORT_DIR/platform-tools/adb"; do
    [ -n "$p" ] && [ -x "$p" ] && { echo "$p"; return 0; }
  done
  return 1
}

if ADB=$(find_adb); then
  info "adb found: $ADB"
elif command -v brew >/dev/null 2>&1; then
  info "Installing adb with Homebrew…"
  brew install --cask android-platform-tools >/dev/null
  ADB=$(find_adb) || fail "adb install via Homebrew failed."
  info "adb installed: $ADB"
else
  info "Downloading Android platform-tools (adb) from Google…"
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/pt.zip" "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"
  mkdir -p "$SUPPORT_DIR"
  rm -rf "$SUPPORT_DIR/platform-tools"
  ditto -x -k "$tmp/pt.zip" "$SUPPORT_DIR"
  rm -rf "$tmp"
  ADB=$(find_adb) || fail "Could not install adb."
  info "adb installed: $ADB"
fi

# 2. the app ---------------------------------------------------------------------
if [ -w /Applications ]; then DEST=/Applications; else DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
info "Downloading the latest Mdroid…"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/Mdroid.zip" "https://github.com/$REPO/releases/latest/download/Mdroid.zip" \
  || fail "Download failed. Check your internet connection."
ditto -x -k "$tmp/Mdroid.zip" "$tmp/out"
[ -d "$tmp/out/$APP_NAME" ] || fail "The download did not contain $APP_NAME."

pkill -x Mdroid 2>/dev/null || true
rm -rf "$DEST/$APP_NAME"
mv "$tmp/out/$APP_NAME" "$DEST/"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME" 2>/dev/null || true
info "Installed: $DEST/$APP_NAME"

# 3. done ------------------------------------------------------------------------
echo
bold "Mdroid is ready."
info "On your phone: Settings › About phone › tap Build number 7 times,"
info "then Settings › System › Developer options › turn on USB debugging."
info "Plug the phone in, tap Allow on the phone, and Mdroid starts mirroring."
echo
open "$DEST/$APP_NAME"
