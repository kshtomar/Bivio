#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$PWD/build/Bivio.app"
RES="$APP/Contents/Resources"
# Tectonic: the official 0.17.0 release for Apple silicon, checked against the SHA-256 GitHub
# publishes for it, and cached in build/vendor. TECTONIC_BINARY overrides it (for example a
# build of your own); then the binary is used as given.
TECTONIC_VERSION=0.17.0
TECTONIC_SHA256=a3f1cac7c5678f01661a92212f58480ae3b0634115d880dbc59e2953ded45667
if [ -n "${TECTONIC_BINARY:-}" ]; then
    TECTONIC_BIN="$TECTONIC_BINARY"
else
    VENDOR="$PWD/build/vendor/tectonic-$TECTONIC_VERSION"
    TECTONIC_BIN="$VENDOR/tectonic"
    if [ ! -x "$TECTONIC_BIN" ]; then
        mkdir -p "$VENDOR"
        ARCHIVE="$VENDOR/tectonic.tar.gz"
        curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "$ARCHIVE" \
            "https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%40$TECTONIC_VERSION/tectonic-$TECTONIC_VERSION-aarch64-apple-darwin.tar.gz"
        echo "$TECTONIC_SHA256  $ARCHIVE" | shasum -a 256 -c - >/dev/null || { rm -f "$ARCHIVE"; echo "The Tectonic download doesn't match its pinned SHA-256; not using it." >&2; exit 1; }
        [ "$(tar -tzf "$ARCHIVE")" = "tectonic" ] || { echo "The Tectonic archive holds more than the tectonic program." >&2; exit 1; }
        tar -xzf "$ARCHIVE" -C "$VENDOR" --no-same-owner tectonic
        rm -f "$ARCHIVE"
    fi
fi
[ -x "$TECTONIC_BIN" ] || { echo "No executable Tectonic at $TECTONIC_BIN." >&2; exit 1; }
if [ ! -d MCP/node_modules/@modelcontextprotocol/sdk ]; then echo "Run npm --prefix MCP ci before building." >&2; exit 1; fi
mkdir -p "$APP/Contents/MacOS" "$RES/Examples/Welcome" "$RES/Examples/Sample Report"
export CLANG_MODULE_CACHE_PATH="$PWD/build/clang-cache-v3"
# Clang's module cache records its own absolute path, so a cache from before the checkout was
# moved or renamed fails the build. Start a fresh one whenever that path changes.
if [ "$(cat "$CLANG_MODULE_CACHE_PATH/.path" 2>/dev/null)" != "$CLANG_MODULE_CACHE_PATH" ]; then
    rm -rf "$CLANG_MODULE_CACHE_PATH"; mkdir -p "$CLANG_MODULE_CACHE_PATH"
    printf '%s' "$CLANG_MODULE_CACHE_PATH" > "$CLANG_MODULE_CACHE_PATH/.path"
fi
swiftc -swift-version 5 "${BIVIO_SWIFT_OPTIMIZATION:--O}" -target arm64-apple-macosx14.0 -framework AppKit -framework PDFKit -framework UniformTypeIdentifiers Sources/*.swift tests/*.swift Reconstruct/Sources/Core/OCRData.swift Reconstruct/Sources/Tests/Generator.swift Reconstruct/Sources/Tests/Assets.swift -o "$APP/Contents/MacOS/Bivio"
# The PDF parser is isolated from the editor and linked to its pinned, bundled PDFium.
RECONSTRUCT_OUT="$RES/Reconstruct" ./Reconstruct/build.sh --tool-only
clang -O2 -mmacosx-version-min=14.0 -DSYNCTEX_STANDALONE -I Vendor/SyncTeX Vendor/SyncTeX/synctex_main.c Vendor/SyncTeX/synctex_parser.c Vendor/SyncTeX/synctex_parser_utils.c -lz -o "$RES/synctex"
mkdir -p "$RES/Licenses"
cp Vendor/TeXCatalog/catalog.json "$RES/PackageCatalog.json"
cp Vendor/SyncTeX/LICENSE "$RES/Licenses/SyncTeX.txt"
cp LICENSE "$RES/Licenses/Bivio.txt"
cp THIRD-PARTY-NOTICES.md "$RES/Licenses/"
cp Vendor/Tectonic/LICENSE "$RES/Licenses/Tectonic.txt"
mkdir -p "$RES/Licenses/PDFium"
cp -R Vendor/PDFium/. "$RES/Licenses/PDFium/"
mkdir -p "$RES/Symbols"
cp Vendor/Symbols/catalog.json Vendor/Symbols/templates.bin Vendor/Symbols/previews.png "$RES/Symbols/"
cp Vendor/Symbols/ODbL-1.0.txt Vendor/Symbols/MIT-LICENSE-catalog.txt Vendor/Symbols/MIT-LICENSE-recognizer.txt Vendor/Symbols/UPSTREAM.md "$RES/Licenses/"
# The MCP server's timings and limits come from Sources/Tuning.swift, through this file.
"$APP/Contents/MacOS/Bivio" --print-tuning > MCP/tuning.json
npm --prefix MCP run build
mkdir -p "$RES/MCP"
cp MCP/dist/server.mjs MCP/dist/call.mjs "$RES/MCP/"
cp MCP/marketplace/plugins/bivio/server/run.sh "$RES/MCP/run.sh"
cp "$TECTONIC_BIN" "$RES/tectonic"
NEW_CACHE=0
if [ ! -d "$RES/TeXCache" ]; then
    # Never a shared folder such as /tmp: whatever is in the seed ships inside the app.
    SEED="${TECTONIC_CACHE_SEED:-$HOME/Library/Application Support/Bivio/TeXCache}"
    if [ "${BIVIO_FRESH_CACHE:-0}" = 1 ] || [ ! -d "$SEED" ]; then
        # Start from an empty cache (CI, releases, clean Macs): the warm-up below fills it with
        # the pinned Tectonic, from Tectonic's own bundle.
        SEED="$PWD/build/texcache-seed"; rm -rf "$SEED"; mkdir -p "$SEED"
    fi
    [ -d "$SEED" ] || { echo "Set TECTONIC_CACHE_SEED to a populated Tectonic cache." >&2; exit 1; }
    cp -R "$SEED" "$RES/TeXCache"; NEW_CACHE=1
fi
# Warm-up: the seed gets what the bundled examples and the probes in tests/cache-warmup load (every
# text size and shape, math, T1/OT1/TU, fontspec), every core file listed in
# tests/cache-warmup/core-files.txt, and the glyph and encoding files of every font it holds
# (scripts/texcache_audit.py), so ordinary documents build offline. Only what the seed lacks is
# downloaded, and the warm-up runs again only for a new cache or when its inputs change.
CACHE="$RES/TeXCache"; WARMUP="$PWD/build/warmup"; STAMP="$PWD/build/texcache-warmup.stamp"
WARMUP_DOCS=(tests/cache-warmup/*.tex Examples/Welcome/main.tex "Examples/Sample Report/report.tex")
WARMUP_ID="$(cat "${WARMUP_DOCS[@]}" tests/cache-warmup/core-files.txt scripts/texcache_audit.py | shasum -a 256 | cut -c1-64)"
if [ "$NEW_CACHE" = 1 ] || [ "$(cat "$STAMP" 2>/dev/null)" != "$WARMUP_ID" ]; then
    rm -rf "$WARMUP" "$STAMP"; mkdir -p "$WARMUP"
    echo "Warming up the TeX cache (downloads what it lacks from Tectonic's bundle)…"
    for doc in "${WARMUP_DOCS[@]}"; do
        (cd "$(dirname "$doc")" && TECTONIC_CACHE_DIR="$CACHE" "$TECTONIC_BIN" --outdir "$WARMUP" "$(basename "$doc")" >"$WARMUP/$(basename "$doc").txt" 2>&1) \
            || { echo "Could not build Tectonic's cache from $doc (see $WARMUP). The warm-up needs the network." >&2; exit 1; }
    done
    # "bundle cat" fetches a file from the bundle and keeps it in the cache; eight at a time.
    fetch() { xargs -P 8 -n 1 env TECTONIC_CACHE_DIR="$CACHE" "$TECTONIC_BIN" -X bundle cat >/dev/null 2>>"$WARMUP/fetch.txt"; }
    python3 -I scripts/texcache_audit.py missing "$CACHE" tests/cache-warmup/core-files.txt | fetch \
        && python3 -I scripts/texcache_audit.py glyphs "$CACHE" | fetch \
        && python3 -I scripts/texcache_audit.py verify "$CACHE" tests/cache-warmup/core-files.txt \
        || { echo "Could not fetch the core TeX files into Tectonic's cache (see $WARMUP/fetch.txt)." >&2; exit 1; }
    printf '%s' "$WARMUP_ID" > "$STAMP"
fi
cp -R "Examples/Sample Report/." "$RES/Examples/Sample Report/"
# Avoid carrying stale compilation artifacts into the bundled example.
rm -f "$RES/Examples/Sample Report/report.log" "$RES/Examples/Sample Report/report.pdf"
cp "Examples/Welcome/main.tex" "$RES/Examples/Welcome/main.tex"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Bivio</string>
<key>CFBundleIdentifier</key><string>local.bivio.editor</string>
<key>CFBundleName</key><string>Bivio</string>
<key>CFBundleDisplayName</key><string>Bivio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.6.0</string>
<key>CFBundleVersion</key><string>19</string>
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
build/make-icon build/Bivio.iconset
python3 scripts/make_icns.py
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string Bivio" "$APP/Contents/Info.plist"
# Sign outside iCloud-backed Documents, where Finder metadata can race codesign.
SIGNING_DIR="$(mktemp -d /private/tmp/bivio-sign.XXXXXX)"
trap 'rm -rf "$SIGNING_DIR"' EXIT
ditto --noextattr --norsrc "$APP" "$SIGNING_DIR/Bivio.app"
xattr -cr "$SIGNING_DIR/Bivio.app"
codesign --force --deep --sign - "$SIGNING_DIR/Bivio.app"
codesign --verify --deep --strict "$SIGNING_DIR/Bivio.app"
ditto --noextattr --norsrc "$SIGNING_DIR/Bivio.app" "$APP"
printf 'Built %s\n' "$APP"
