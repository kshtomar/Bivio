#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$PWD/build/LaTeX Workbench.app"
RES="$APP/Contents/Resources"
TECTONIC_BIN="${TECTONIC_BINARY:-/Users/kshitij.tomar/.cache/codex-runtimes/codex-primary-runtime/dependencies/native/tectonic/tectonic}"
if [ ! -x "$TECTONIC_BIN" ] && [ -z "${TECTONIC_BINARY:-}" ]; then TECTONIC_BIN="$(command -v tectonic || true)"; fi
if [ ! -x "$TECTONIC_BIN" ]; then echo "Set TECTONIC_BINARY to an executable Tectonic compiler." >&2; exit 1; fi
if [ ! -d MCP/node_modules/@modelcontextprotocol/sdk ]; then echo "Run npm --prefix MCP ci before building." >&2; exit 1; fi
mkdir -p "$APP/Contents/MacOS" "$RES/Examples/Welcome" "$RES/Examples/Assignment 4"
export CLANG_MODULE_CACHE_PATH="$PWD/build/clang-cache-v3"
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 -framework AppKit -framework PDFKit -framework UniformTypeIdentifiers Sources/*.swift tests/*.swift -o "$APP/Contents/MacOS/LaTeXWorkbench"
clang -O2 -mmacosx-version-min=14.0 -DSYNCTEX_STANDALONE -I Vendor/SyncTeX Vendor/SyncTeX/synctex_main.c Vendor/SyncTeX/synctex_parser.c Vendor/SyncTeX/synctex_parser_utils.c -lz -o "$RES/synctex"
mkdir -p "$RES/Licenses"
cp Vendor/TeXCatalog/catalog.json "$RES/PackageCatalog.json"
cp Vendor/SyncTeX/LICENSE "$RES/Licenses/SyncTeX.txt"
mkdir -p "$RES/Symbols"
cp Vendor/Symbols/catalog.json Vendor/Symbols/templates.bin Vendor/Symbols/previews.png "$RES/Symbols/"
cp Vendor/Symbols/ODbL-1.0.txt Vendor/Symbols/MIT-LICENSE-catalog.txt Vendor/Symbols/MIT-LICENSE-recognizer.txt Vendor/Symbols/UPSTREAM.md "$RES/Licenses/"
npm --prefix MCP run build
mkdir -p "$RES/MCP"
cp MCP/dist/server.mjs MCP/dist/call.mjs "$RES/MCP/"
cp MCP/marketplace/plugins/latex-workbench/server/run.sh "$RES/MCP/run.sh"
cp "$TECTONIC_BIN" "$RES/tectonic"
if [ ! -d "$RES/TeXCache" ]; then
    SEED="${TECTONIC_CACHE_SEED:-$HOME/Library/Application Support/LaTeX Workbench/TeXCache}"
    if [ ! -d "$SEED" ]; then SEED=/private/tmp/assignment4-tectonic-cache; fi
    [ -d "$SEED" ] || { echo "Set TECTONIC_CACHE_SEED to a populated Tectonic cache." >&2; exit 1; }
    cp -R "$SEED" "$RES/TeXCache"
fi
cp -R "Examples/Assignment 4/." "$RES/Examples/Assignment 4/"
# Avoid carrying stale compilation artifacts into the bundled example.
rm -f "$RES/Examples/Assignment 4/assignment4_template.log"
cp "Examples/Welcome/main.tex" "$RES/Examples/Welcome/main.tex"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LaTeXWorkbench</string>
<key>CFBundleIdentifier</key><string>local.latexworkbench.editor</string>
<key>CFBundleName</key><string>LaTeX Workbench</string>
<key>CFBundleDisplayName</key><string>LaTeX Workbench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.1</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>LaTeX Source</string>
<key>CFBundleTypeExtensions</key><array><string>tex</string></array>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
</dict></plist>
PLIST
swiftc -swift-version 5 scripts/Icon.swift -o build/make-icon
build/make-icon build/LaTeXWorkbench.iconset
python3 scripts/make_icns.py
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string LaTeXWorkbench" "$APP/Contents/Info.plist"
# Sign outside iCloud-backed Documents, where Finder metadata can race codesign.
SIGNING_DIR="$(mktemp -d /private/tmp/workbench-sign.XXXXXX)"
trap 'rm -rf "$SIGNING_DIR"' EXIT
ditto --noextattr --norsrc "$APP" "$SIGNING_DIR/LaTeX Workbench.app"
xattr -cr "$SIGNING_DIR/LaTeX Workbench.app"
codesign --force --deep --sign - "$SIGNING_DIR/LaTeX Workbench.app"
codesign --verify --deep --strict "$SIGNING_DIR/LaTeX Workbench.app"
ditto --noextattr --norsrc "$SIGNING_DIR/LaTeX Workbench.app" "$APP"
printf 'Built %s\n' "$APP"
