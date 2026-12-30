#!/usr/bin/env bash
# Builds VoiceToText.app with SwiftPM (no Xcode needed) and, with --install, copies it to
# /Applications/OpenVoiceType.app (where the DMG puts it, so there's only ever one copy) and launches it. The app bundles its own whisper-server, whisper-cli and llama-server
# (scripts/build-deps.sh, cached after the first build), so it runs on a Mac without Homebrew.
#
#   VERSION=0.2.0      sets the version (default: the one in app/Info.plist); release.sh passes the tag
#   BUNDLE_DEPS=off    skips the bundled helpers (the script then uses Homebrew's)
#   BUNDLE_APPLE=off   skips ovt-apple, Apple's on-device engines (built only with Swift 6.2+ and the macOS 26 SDK)
#   SIGN_IDENTITY=...  signs with this identity (release.sh); default: the local one from setup-signing.sh
#   OVT_POLAR_ORG=… OVT_STORE_URL=… OVT_EARLY_CUTOFF=YYYY-MM-DD  makes a store build (trial and licence). All three
#                      are needed together; also OVT_PORTAL_URL, OVT_PRICE (default $29.99) and OVT_LICENSE_API.
#                      Without them it's a community build with everything unlocked
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="VoiceToText"
BUNDLE_ID="io.github.mahfuzur.openvoicetype"
PRODUCT_NAME="OpenVoiceType" # the name users see: the installed app, the DMG
PKG_DIR="$REPO_DIR/app"
OUT="$PKG_DIR/build/$APP_NAME.app"
INSTALL_DIR="/Applications"
BUNDLE_DEPS="${BUNDLE_DEPS:-on}"
BUNDLE_APPLE="${BUNDLE_APPLE:-on}"

# A store build is all or nothing: a half-set one would quietly ship with everything unlocked, or with nobody
# counted as an earlier user. So check before anything is built.
STORE_BUILD=off
if [[ -n "${OVT_POLAR_ORG:-}" || -n "${OVT_STORE_URL:-}" || -n "${OVT_EARLY_CUTOFF:-}" ]]; then
  if [[ -z "${OVT_POLAR_ORG:-}" || -z "${OVT_STORE_URL:-}" ]]; then
    echo "A store build needs both OVT_POLAR_ORG and OVT_STORE_URL (unset all OVT_* for a community build)." >&2
    exit 1
  fi
  # People who used the app before it was sold keep everything, for good. This is the day "before" ends (00:00 UTC).
  # A day the month doesn't have (2027-02-30) fails too: BSD date rolls it over, so it doesn't come back the same.
  if [[ ! "${OVT_EARLY_CUTOFF:-}" =~ ^20[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]] \
    || [[ "$(date -j -u -f %Y-%m-%d "$OVT_EARLY_CUTOFF" +%Y-%m-%d 2>/dev/null)" != "$OVT_EARLY_CUTOFF" ]]; then
    echo "A store build needs OVT_EARLY_CUTOFF=YYYY-MM-DD: installs set up before that day keep everything." >&2
    exit 1
  fi
  STORE_BUILD=on
fi

# Prerequisites first, with what to do about them (a fresh Mac has neither).
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null; then
  echo "The Xcode Command Line Tools are missing. Install them with: xcode-select --install" >&2
  exit 1
fi
if [[ "$BUNDLE_DEPS" == on ]] && ! "$REPO_DIR/scripts/build-deps.sh" --check >/dev/null 2>&1 && ! command -v cmake >/dev/null; then
  echo "cmake is needed to build whisper.cpp and llama.cpp into the app: brew install cmake" >&2
  echo "(Just want to use the app? Download the DMG from the latest release instead: see the README.)" >&2
  exit 1
fi

echo "Building the app..."
swift build -c release --package-path "$PKG_DIR"
BIN_DIR="$(swift build -c release --package-path "$PKG_DIR" --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources/ThirdPartyLicenses"
cp "$BIN_DIR/$APP_NAME" "$OUT/Contents/MacOS/$APP_NAME"
cp "$PKG_DIR/Info.plist" "$OUT/Contents/Info.plist"
cp "$REPO_DIR/scripts/dictate.sh" "$OUT/Contents/Resources/dictate.sh"
cp -R "$REPO_DIR/prompts" "$OUT/Contents/Resources/prompts"
cp "$PKG_DIR/Resources/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"
chmod +x "$OUT/Contents/Resources/dictate.sh"
cp "$REPO_DIR/LICENSE" "$OUT/Contents/Resources/ThirdPartyLicenses/voice-to-text.txt"

if [[ -n "${VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$OUT/Contents/Info.plist"
  # A build number that grows with every release: the commit count.
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git -C "$REPO_DIR" rev-list --count HEAD)" "$OUT/Contents/Info.plist"
fi

# The store, for a release that is sold (docs/plans/M8-paid-release.md). Without the OVT_* variables the app is a
# community build: nothing is locked and no licence is asked for. None of these is a secret.
if [[ "$STORE_BUILD" == on ]]; then
  plist_add() { [[ -z "$2" ]] || /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$OUT/Contents/Info.plist"; }
  plist_add OVTPolarOrganization "$OVT_POLAR_ORG"
  plist_add OVTStoreURL "$OVT_STORE_URL"
  plist_add OVTPortalURL "${OVT_PORTAL_URL:-}"
  plist_add OVTPrice "${OVT_PRICE:-\$29.99}"
  plist_add OVTEarlyCutoff "$OVT_EARLY_CUTOFF"
  plist_add OVTLicenseAPI "${OVT_LICENSE_API:-}"
  echo "Store build: licences from Polar organization $OVT_POLAR_ORG; installs from before $OVT_EARLY_CUTOFF keep everything"
fi

if [[ "$BUNDLE_DEPS" == on ]]; then
  DEPS_BIN="$("$REPO_DIR/scripts/build-deps.sh" | tail -1)"
  mkdir -p "$OUT/Contents/Helpers"
  cp "$DEPS_BIN"/whisper-server "$DEPS_BIN"/whisper-cli "$DEPS_BIN"/llama-server "$OUT/Contents/Helpers/"
  cp "$DEPS_BIN"/../licenses/*.txt "$OUT/Contents/Resources/ThirdPartyLicenses/"
fi

# ovt-apple (app/AppleHelper): SpeechAnalyzer and Apple's language model need the macOS 26 SDK. An older toolchain
# builds the app without it, and the Apple engines just don't appear.
apple_toolchain() {
  local swift sdk
  swift="$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+)\.([0-9]+).*/\1 \2/p' | head -1)"
  sdk="$(xcrun --show-sdk-version 2>/dev/null | cut -d. -f1)"
  [[ -n "$swift" && -n "$sdk" ]] || return 1
  read -r major minor <<<"$swift"
  ((major > 6 || (major == 6 && minor >= 2))) && ((sdk >= 26))
}
if [[ "$BUNDLE_APPLE" == on ]]; then
  if apple_toolchain; then
    echo "Building ovt-apple..."
    swift build -c release --package-path "$PKG_DIR/AppleHelper"
    mkdir -p "$OUT/Contents/Helpers"
    cp "$(swift build -c release --package-path "$PKG_DIR/AppleHelper" --show-bin-path)/ovt-apple" "$OUT/Contents/Helpers/"
  else
    echo "note: Swift 6.2+ and the macOS 26 SDK are needed for Apple's on-device engines; building without ovt-apple" >&2
  fi
fi

# Sign with a stable identity so permission grants survive rebuilds and updates: SIGN_IDENTITY (release.sh), or the
# local one from setup-signing.sh. Falls back to ad-hoc signing, where every rebuild needs Accessibility granted again.
# The helpers are signed first: a bundle's signature covers the code inside it.
SIGN_ARGS=()
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  SIGN_ARGS=(--sign "$SIGN_IDENTITY" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"})
  # Developer ID builds need the hardened runtime (for notarization), and the app then needs the mic entitlement.
  if [[ "$SIGN_IDENTITY" == "Developer ID"* ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
  fi
else
  IDENTITY="Voice to Text Local Signing"
  KEYCHAIN="$HOME/Library/Keychains/voice-to-text-signing.keychain-db"
  PASS_FILE="$HOME/.config/voice-to-text/signing-keychain-password"
  if [[ -f "$KEYCHAIN" && -f "$PASS_FILE" ]]; then
    security unlock-keychain -p "$(cat "$PASS_FILE")" "$KEYCHAIN"
    # A maintainer's keychain also holds the release certificate (setup-signing.sh): sign like a release, so a local
    # build and a downloaded release are the same app to macOS and keep the same permission grants.
    if security find-certificate -c "Voice to Text Release" "$KEYCHAIN" >/dev/null 2>&1; then
      IDENTITY="Voice to Text Release"
    fi
    SIGN_ARGS=(--sign "$IDENTITY" --keychain "$KEYCHAIN")
  else
    echo "warning: no stable signing identity (run scripts/setup-signing.sh); using ad-hoc signing" >&2
    SIGN_ARGS=(--sign -)
  fi
fi
sign_failed() {
  echo "Signing $1 failed (above). Check the Command Line Tools with: xcode-select -p && xcrun --find codesign_allocate" >&2
  echo "If they look broken, reinstall them: sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install" >&2
  exit 1
}
for helper in "$OUT"/Contents/Helpers/*; do
  [[ -f "$helper" ]] || continue
  codesign --force "${SIGN_ARGS[@]}" "$helper" || sign_failed "$helper"
done
codesign --force "${SIGN_ARGS[@]}" --entitlements "$PKG_DIR/VoiceToText.entitlements" --identifier "$BUNDLE_ID" "$OUT" ||
  sign_failed "$OUT"
echo "Built $OUT"

# Installed under the product name, like the DMG does, replacing any older copy (including one named VoiceToText.app).
# A copy under the old name, "Voice to Text.app", is left for the app to offer to trash (Migration.swift).
if [[ "${1:-}" == "--install" ]]; then
  INSTALLED="$INSTALL_DIR/$PRODUCT_NAME.app"
  pkill -x "$APP_NAME" 2>/dev/null || true
  mkdir -p "$INSTALL_DIR"
  rm -rf "${INSTALL_DIR:?}/$APP_NAME.app" "$INSTALLED"
  cp -R "$OUT" "$INSTALLED"
  echo "Installed $INSTALLED"
  open "$INSTALLED"
fi
