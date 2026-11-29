#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${ROOT}/.build"
APP="${BUILD_DIR}/Build/Products/Release/Sling.app"
ENTITLEMENTS="${ROOT}/Sling/Sling.entitlements"

say() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\n\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

say "Sling build"
if ! command -v xcodebuild >/dev/null 2>&1; then
  fail "xcodebuild was not found. Install Xcode 26 or newer, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi

XCODE_VERSION="$(xcodebuild -version | head -1)"
say "Using ${XCODE_VERSION}"
if ! xcodebuild -version | grep -Eq 'Xcode (2[6-9]|[3-9][0-9])'; then
  printf '\033[1;33mWarning:\033[0m Sling targets macOS 26 and is designed for Xcode 26 or newer. Continuing anyway.\n'
fi

say "Building universal Release app (Intel + Apple Silicon)"
xcodebuild \
  -project "${ROOT}/Sling.xcodeproj" \
  -scheme Sling \
  -configuration Release \
  -derivedDataPath "${BUILD_DIR}" \
  ARCHS="x86_64 arm64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

[ -d "${APP}" ] || fail "The build finished but ${APP} was not found."
xattr -cr "${APP}" 2>/dev/null || true

say "Ad-hoc signing with the Sling sandbox entitlements"
if ! codesign --force --sign - --entitlements "${ENTITLEMENTS}" "${APP}"; then
  printf '\033[1;33mWarning:\033[0m Could not apply the sandbox entitlements. Signing without them.\n'
  codesign --force --sign - "${APP}" || fail "codesign failed. Open the project in Xcode and select your development team."
fi

codesign --verify --strict "${APP}" >/dev/null 2>&1 || fail "The app signature did not verify."
printf '\n\033[1;32mBuilt:\033[0m %s\n' "${APP}"
printf 'Run it with:\n  open "%s"\n' "${APP}"
