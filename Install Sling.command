#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="${ROOT}/.build/Build/Products/Release/Sling.app"
DEST=""

say() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
fail() {
  printf '\n\033[1;31mInstallation could not finish:\033[0m %s\n' "$*" >&2
  if [ -t 0 ]; then
    printf '\nPress Return to close this window.'
    read -r _ || true
  fi
  exit 1
}

if [ "$(uname -s)" != "Darwin" ]; then
  fail "Sling is a macOS application. Run this installer on macOS 26."
fi

say "Welcome to Sling"
printf 'This installer will build Sling from source with Xcode, install it, and open it.\n'
printf 'It does not download a prebuilt app; everything is built locally on your Mac.\n'

if ! command -v xcodebuild >/dev/null 2>&1; then
  fail "Xcode is required. Install Xcode 26 or newer from the App Store, open it once to accept the license, then run this installer again."
fi

if ! xcodebuild -version | grep -Eq 'Xcode (2[6-9]|[3-9][0-9])'; then
  printf '\033[1;33mWarning:\033[0m Sling targets macOS 26 and is designed for Xcode 26 or newer.\n'
fi

say "Building Sling"
if ! "${ROOT}/build.sh"; then
  fail "The build failed. Open Sling.xcodeproj in Xcode to inspect the error, or run build.sh in Terminal for the full log."
fi

[ -d "${APP}" ] || fail "The build completed without producing Sling.app."

say "Choosing an install location"
if [ -w "/Applications" ]; then
  DEST="/Applications/Sling.app"
elif mkdir -p "${HOME}/Applications" 2>/dev/null && [ -w "${HOME}/Applications" ]; then
  DEST="${HOME}/Applications/Sling.app"
else
  fail "Neither /Applications nor ~/Applications is writable. Move Sling.app there manually."
fi

say "Installing to ${DEST}"
osascript -e 'tell application "Sling" to quit' >/dev/null 2>&1 || true
sleep 0.4
pkill -x Sling >/dev/null 2>&1 || true
sleep 0.3
rm -rf "${DEST}" 2>/dev/null || true
if ! ditto "${APP}" "${DEST}"; then
  fail "Could not copy Sling into ${DEST}. An older copy may be open, or the folder may need administrator permission."
fi

xattr -dr com.apple.quarantine "${DEST}" 2>/dev/null || true

say "Launching Sling"
open "${DEST}" || fail "Sling was installed at ${DEST}, but macOS could not open it. Open it once from Finder."

printf '\n\033[1;32mSling is installed.\033[0m\n'
printf 'Location: %s\n' "${DEST}"
printf '\nTo make Sling your default browser, open Sling Settings > Default Browser.\n'
printf 'For Safari bookmarks, history, and tabs, open Settings > Safari Import.\n'
printf '\nApple does not expose Safari passwords to third-party browsers. Export them from the Passwords app and import the CSV in Sling Settings > Passwords.\n'
if [ -t 0 ]; then
  printf '\nPress Return to close this window.'
  read -r _ || true
fi
