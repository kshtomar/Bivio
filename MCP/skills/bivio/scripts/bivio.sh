#!/bin/sh
set -eu
APP="${BIVIO_APP:-$HOME/Applications/Bivio.app}"
CLIENT="$APP/Contents/Resources/MCP/call.mjs"
if [ ! -f "$CLIENT" ]; then echo "Install the bridge-enabled Bivio app first: $APP" >&2; exit 1; fi
if command -v node >/dev/null 2>&1; then exec node "$CLIENT" "$@"; fi
for runtime in /opt/homebrew/bin/node /usr/local/bin/node; do
    if [ -x "$runtime" ]; then exec "$runtime" "$CLIENT" "$@"; fi
done
echo "Bivio MCP requires Node.js on this Mac." >&2
exit 1
