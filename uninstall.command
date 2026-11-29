#!/bin/bash
set -euo pipefail

say() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }

say "Sling uninstaller"
osascript -e 'tell application "Sling" to quit' >/dev/null 2>&1 || true
sleep 0.4
pkill -x Sling >/dev/null 2>&1 || true
sleep 0.3

for APP in "/Applications/Sling.app" "${HOME}/Applications/Sling.app"; do
  if [ -d "${APP}" ]; then
    say "Removing ${APP}"
    rm -rf "${APP}" || {
      printf 'Could not remove %s. Move it to the Trash manually.\n' "${APP}"
    }
  fi
done

printf '\nSling keeps its library, session, preferences, and Keychain vault in your user folder.\n'
printf 'Remove that data too? [y/N] '
read -r REMOVE_DATA || REMOVE_DATA="n"
case "${REMOVE_DATA}" in
  y|Y|yes|YES)
    say "Removing Sling user data"
    rm -rf "${HOME}/Library/Application Support/Sling"
    rm -rf "${HOME}/Library/Containers/com.sling.browser"
    rm -rf "${HOME}/Library/Caches/com.sling.browser"
    rm -rf "${HOME}/Library/Saved Application State/com.sling.browser.savedState"
    defaults delete com.sling.browser >/dev/null 2>&1 || true
    security delete-generic-password -s "com.sling.browser.password-vault" -a "primary" >/dev/null 2>&1 || true
    printf 'Removed Sling data and the Sling Keychain vault.\n'
    ;;
  *)
    printf 'Kept Sling data in ~/Library/Application Support/Sling and the Keychain.\n'
    ;;
esac

printf '\nSling has been uninstalled.\n'
if [ -t 0 ]; then
  printf 'Press Return to close this window.'
  read -r _ || true
fi
