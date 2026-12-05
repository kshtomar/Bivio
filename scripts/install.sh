#!/bin/bash
# Installs build/Bivio.app as ~/Applications/Bivio.app (or $BIVIO_INSTALL_PATH), as an update of
# the Bivio already there: same place, same app ID. The new app is copied, signed and verified in a
# private staging folder first, then swapped in whole, so no file from an older version stays inside
# it and a failed install leaves the old app as it was. Afterwards macOS is told the installed app
# is Bivio and to forget the build copy, so Spotlight, Open With and the Dock offer only this one.
#
# Signing: with the local identity from scripts/make-signing-identity.sh ("Bivio Local Signing", or
# $BIVIO_SIGNING_IDENTITY), every update is the same app to macOS and keeps its privacy permissions.
# Without it the app is signed ad hoc, a fingerprint of this exact build, and macOS asks for them
# again after the update.
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="$PWD/build/Bivio.app"
DESTINATION="${BIVIO_INSTALL_PATH:-$HOME/Applications/Bivio.app}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
IDENTITY="${BIVIO_SIGNING_IDENTITY:-Bivio Local Signing}"
if security find-identity -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY\""; then SIGN="$IDENTITY"; else SIGN=-; fi
set +e
/usr/bin/pgrep -x Bivio >/dev/null
PROCESS_STATUS=$?
set -e
case "$PROCESS_STATUS" in
    0) echo "Quit Bivio normally first so its save handler can preserve your edits. No app was replaced." >&2; exit 1 ;;
    1) ;;
    *) echo "Cannot inspect running processes; no app was replaced." >&2; exit 1 ;;
esac
[ -x "$SOURCE/Contents/MacOS/Bivio" ] || { echo "Build the app first." >&2; exit 1; }
mkdir -p "$(dirname "$DESTINATION")"
STAGE=$(mktemp -d /private/tmp/bivio-install.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
ditto --noextattr --norsrc "$SOURCE" "$STAGE/Bivio.app"
xattr -cr "$STAGE/Bivio.app"
codesign --force --deep --sign "$SIGN" "$STAGE/Bivio.app"
codesign --verify --deep --strict "$STAGE/Bivio.app"
if [ "$SIGN" != - ]; then   # macOS must know it by the certificate, not by this build's fingerprint
    codesign -d -r- "$STAGE/Bivio.app" 2>&1 | grep -q '^designated => identifier "[^"]*" and certificate leaf = H"' \
        || { echo "Signed with \"$SIGN\", but its designated requirement isn't the certificate; no app was replaced." >&2; exit 1; }
fi
# Swap: the installed app moves into the staging folder (deleted on exit), the new one into its place.
[ -e "$DESTINATION" ] && mv "$DESTINATION" "$STAGE/previous.app"
if ! mv "$STAGE/Bivio.app" "$DESTINATION"; then
    [ -e "$STAGE/previous.app" ] && mv "$STAGE/previous.app" "$DESTINATION"
    echo "Could not move the new app into place; the installed Bivio is unchanged." >&2; exit 1
fi
codesign --verify --deep --strict "$DESTINATION"
"$LSREGISTER" -f "$DESTINATION" >/dev/null 2>&1 || true
"$LSREGISTER" -u "$SOURCE" >/dev/null 2>&1 || true
if [ "$SIGN" = - ]; then
    printf 'Installed and verified %s (signed ad hoc: macOS asks for its permissions again;\nscripts/make-signing-identity.sh makes an identity that keeps them across updates)\n' "$DESTINATION"
else
    printf 'Installed and verified %s (signed by "%s")\n' "$DESTINATION" "$SIGN"
fi
