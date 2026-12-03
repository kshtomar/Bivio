#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if command -v node >/dev/null 2>&1; then exec node "$HERE/server.mjs" "$@"; fi
for runtime in /opt/homebrew/bin/node /usr/local/bin/node; do
    if [ -x "$runtime" ]; then exec "$runtime" "$HERE/server.mjs" "$@"; fi
done
echo "LaTeX Workbench MCP needs Node.js installed on this Mac." >&2
exit 1
