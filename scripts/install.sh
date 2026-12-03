#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="$PWD/build/LaTeX Workbench.app"
DESTINATION="${WORKBENCH_INSTALL_PATH:-$HOME/Applications/LaTeX Workbench.app}"
set +e
/usr/bin/pgrep -x LaTeXWorkbench >/dev/null
PROCESS_STATUS=$?
set -e
case "$PROCESS_STATUS" in
    0) echo "Quit Workbench normally first so its save handler can preserve your edits. No app was replaced." >&2; exit 1 ;;
    1) ;;
    *) echo "Cannot inspect running processes; no app was replaced." >&2; exit 1 ;;
esac
[ -x "$SOURCE/Contents/MacOS/LaTeXWorkbench" ] || { echo "Build the app first." >&2; exit 1; }
mkdir -p "$(dirname "$DESTINATION")"
ditto --noextattr --norsrc "$SOURCE" "$DESTINATION"
xattr -cr "$DESTINATION"
codesign --force --deep --sign - "$DESTINATION"
codesign --verify --deep --strict "$DESTINATION"
printf 'Installed and verified %s\n' "$DESTINATION"
