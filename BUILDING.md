# Build and maintain Bivio

The app targets Apple Silicon macOS 14 or newer, using Swift/AppKit/PDFKit and the macOS Command Line Tools. Full Xcode is not required. Build on macOS with `swiftc`, `clang`, Python 3, Node.js and npm available. The Node dependency lockfile is in `MCP/`; it pins the official MCP SDK, Zod and esbuild. Python package dependencies are not needed for ordinary builds. Regenerating the vendored symbol database requires PyYAML; see `Vendor/Symbols/UPSTREAM.md`.

## Build

From this source folder:

```sh
npm --prefix MCP ci
./scripts/build.sh
```

For a first build on a different Mac, provide the compiler and a compatible, populated Tectonic cache:

```sh
TECTONIC_BINARY=/absolute/path/to/tectonic \
TECTONIC_CACHE_SEED=/absolute/path/to/TeXCache \
./scripts/build.sh
```

On this Mac, the existing Codex runtime supplies the compiler bootstrap binary. If that path is absent, the script looks for `tectonic` on PATH. An explicitly provided `TECTONIC_BINARY` must be executable. The seed is copied only when the app resources do not already contain TeXCache; this Mac uses the installed app cache as its default seed, and `BIVIO_FRESH_CACHE=1` starts from an empty one. The built app bundles its own compiler/cache and does not depend on Codex runtime paths at execution time.

The build then warms the seed up so ordinary documents build offline: it compiles `tests/cache-warmup/*.tex` (every text size from 5 to 24.88pt in roman, italic, slanted, small caps, bold, bold italic, typewriter and sans; TU, T1 and OT1; Latin Modern and Computer Modern; fontspec; math with the AMS, Euler, rsfs and LaTeX symbol fonts) and the bundled examples, fetches every file in `tests/cache-warmup/core-files.txt` (LaTeX base and tools, the l3 packages, amsmath, amscls, amsfonts, fontspec, Computer Modern, EC, Latin Modern, and every package that comes with Bivio, whole) and the glyph and encoding files of every font in the cache, and checks the result with `scripts/texcache_audit.py verify`. Only what the seed lacks is downloaded, from Tectonic's bundle, so the first build after the warm-up changes needs the network; the warm-up reruns only when its inputs change (`build/texcache-warmup.stamp`). On a Mac with TeX Live, `scripts/texcache_audit.py make-list` regenerates the core list from TeX Live's package database, and `report` audits a cache against it. Normal compilation stays offline, and package installation is an explicit app action.

The build compiles app and test sources, builds the standalone SyncTeX helper, copies package and symbol catalogs and licenses, regenerates MCP server/client bundles and plugin skill copies, includes example projects, generates the icon, and signs a staged app in `/private/tmp` before copying it back. The output is `build/Bivio.app`. Current app version: 0.5.2; local plugin/MCP version: 0.2.3. This personal build is ad-hoc signed; it is not a notarized public distribution.

## Timings and limits

Every timing, limit and size Bivio uses lives in `Sources/Tuning.swift`, grouped by area (editing, preview, projects, compile, packages, agents), each with a one-line reason. Change a value there and rebuild: the app, the sandbox limits and the MCP server all follow. The MCP server and its command-line client read the values they need from `MCP/tuning.json`, which `scripts/build.sh` writes from the freshly built app (`Bivio --print-tuning`) before bundling them; it is generated and ignored by git, so never edit it. The `tuning` test suite fails if the README, `SECURITY.md` or the Help text quote an outdated value, or if the bundled MCP server was built from different values. A change to `Tuning.swift` runs every suite.

## Test the affected behavior

```sh
./scripts/test-changed.sh --dry-run
./scripts/test-changed.sh
./scripts/test-changed.sh --only agent-bridge,editor-settings,shortcuts,package-reading,symbols,compiler
```

The default runner uses Git changes and the source-to-suite map in `tests/TestRegistry.swift`. Shared infrastructure changes select all suites; `--only` explicitly selects relevant suites. `--all` runs everything, including network package tests. Test selection is targeted, not a claim that every test runs after every edit. `--list-tests` on the built executable prints the map. Native window suites require access to the macOS graphics session and use isolated preferences, projects and Application Support folders. `agent-bridge` runs the real app plus official-SDK stdio client against a private scratch socket. Never run the integration script against a real user's project.

Reports go under `tests/artifacts/runs/<time>/`. See `TESTING.md` for prior evidence and limits. A test runner rebuilds first; a single suite can also be launched directly using `--test <suite> <fresh-results-folder>` on the built executable. Use new result folders to preserve old evidence.

## Install safely

Quit the running app normally so its delegate saves source. Then:

```sh
./scripts/install.sh
```

The installer refuses while Bivio is running, copies the built bundle to `~/Applications/Bivio.app`, removes extended attributes, signs it and verifies the installed signature. `BIVIO_INSTALL_PATH` can select another destination; the plugin/client expect the standard path unless configured otherwise. Open the updated installed copy and verify the current project and live source through MCP before claiming a successful update. No installer step edits or moves user projects.

## Keep the agent integration in sync

Canonical files are `Sources/AgentAPI.swift`, `Sources/AgentFeatures.swift`, `MCP/server.mjs`, `MCP/skills/bivio/`, and `MCP/tests/`. `npm --prefix MCP run build` regenerates `MCP/dist/`, the marketplace server/client and bundled skill. It does not by itself update an already installed app or plugin cache.

The plugin is the single installed skill entrypoint. Its `skills/bivio/scripts/bivio.sh` provides the fallback MCP client when a chat has not loaded native tools. Validate the canonical skill with the skill-creator validator, then install/update the same marketplace identity through the supported CLI:

```sh
codex plugin marketplace add "$PWD/MCP/marketplace"
codex plugin add bivio@bivio-local --json
```

Bump the plugin manifests' version when changing packaged behavior. Keep portable `plugin.json`/`mcp.json` and compatibility `.codex-plugin/plugin.json`/`.mcp.json` consistent. Let the CLI create the versioned cache; do not patch it manually. Verify the reported installed version, launch the actual installed plugin server, discover its tools, and make harmless calls against the installed app. Compare the installed plugin skill with canonical source and verify its fallback client. Do not also install `~/.codex/skills/bivio/`: that creates a duplicate skill entry. For older installations, verify the plugin fallback first, then move the standalone folder outside the skills directory. Current chats may retain an older tool catalog; the plugin skill's deterministic client can use the updated installed app immediately, while a fresh chat/plugin reload discovers new native tool names.

## Feature completion checklist

For a new user-facing feature, update its native implementation, matching MCP schemas/handlers where agent access is useful, the skill's non-obvious workflow instructions, relevant build/user documentation, and meaningful tests. Verify input bounds and stale source/settings/session conflicts for mutations. Preserve user source and preferences while installing. State any remaining UI-only behavior explicitly: package installation/uninstallation, moving files to Trash and arbitrary OS font installation remain UI-only and are not newly exposed by the current 34-tool API. Visual layout still requires screenshots/native inspection; API checks alone do not establish appearance.
