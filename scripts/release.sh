#!/bin/bash
# Builds a release of LaTeX Workbench for download: signed with a Developer ID and the hardened
# runtime, notarized by Apple, stapled, and zipped with its SHA-256 printed.
#
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=workbench scripts/release.sh
#   scripts/release.sh --adhoc     sign ad hoc with the hardened runtime, for checking it locally
#
# NOTARY_PROFILE names credentials saved once with:
#   xcrun notarytool store-credentials workbench --apple-id you@example.com --team-id TEAMID
# Run it on a clean checkout (CI or a fresh clone), never with local overrides such as
# TECTONIC_BINARY or TECTONIC_CACHE_SEED pointing at unreviewed files.
set -euo pipefail
cd "$(dirname "$0")/.."
ADHOC=0
[ "${1:-}" = "--adhoc" ] && ADHOC=1
if [ "$ADHOC" = 0 ]; then
    : "${DEVELOPER_ID:?Set DEVELOPER_ID to your Developer ID Application identity (security find-identity -v -p codesigning)}"
    : "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile (see the top of this script)}"
    [ -z "${TECTONIC_BINARY:-}" ] || { echo "Unset TECTONIC_BINARY: releases use the pinned, checksum-verified Tectonic." >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "The working tree has uncommitted changes; release from a clean commit." >&2; exit 1; }
fi
IDENTITY="${DEVELOPER_ID:--}"
APP="build/LaTeX Workbench.app"
RES="$APP/Contents/Resources"

# A fresh package cache from the pinned Tectonic, not one from this Mac.
rm -rf "$RES/TeXCache"
WORKBENCH_FRESH_CACHE=1 scripts/build.sh

# Nested programs first, then the app; every one with the hardened runtime and a secure timestamp.
sign() {
    if [ "$ADHOC" = 1 ]; then codesign --force --options runtime -s - "$1"
    else codesign --force --options runtime --timestamp -s "$IDENTITY" "$1"; fi
}
for tool in "$RES/tectonic" "$RES/synctex"; do sign "$tool"; done
sign "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv "$APP" 2>&1 | grep -q 'flags=.*runtime' || { echo "The hardened runtime is not on." >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="build/LaTeX-Workbench-$VERSION.zip"
rm -f "$ZIP"
if [ "$ADHOC" = 1 ]; then
    echo "Signed ad hoc with the hardened runtime (not for distribution)."
    exit 0
fi
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Release: $ZIP"
shasum -a 256 "$ZIP"
echo "Publish the SHA-256 above on the HTTPS download page next to the file."
