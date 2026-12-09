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

The build compiles app and test sources, builds the standalone SyncTeX helper, copies package and symbol catalogs and licenses, regenerates MCP server/client bundles and plugin skill copies, includes example projects, generates the icon, and signs a staged app in `/private/tmp` before copying it back. The output is `build/Bivio.app`. Current app version: 0.6.0; local plugin/MCP version: 0.2.5. This personal build is ad-hoc signed; it is not a notarized public distribution.

## Running a build

Every copy of Bivio (the installed one, `build/Bivio.app`, a build in another worktree) has the app ID `local.bivio.editor`, and they share the settings, the last project and the agent socket. macOS keeps one privacy permission per app ID, tied to one copy's ad-hoc signature, so two copies running at once take the Documents permission from each other and ask again and again. `Sources/SingleCopy.swift` prevents that for ordinary launches (Finder, Spotlight, the Dock, `open`):

- If Bivio is already running (it holds `~/Library/Application Support/Bivio/Running.lock`, which macOS frees when it quits or crashes), the launch passes its files to that Bivio, brings it to the front and quits before opening anything.
- A copy outside `/Applications` and `~/Applications` opens the installed Bivio instead when that one's build number is the same or newer. A newer build (a change being tried out) starts as asked.

To try a build itself, quit Bivio, then `open build/Bivio.app --args --this-copy`. Test runs and launches with `--project` or `--agent-socket` start as asked and leave the lock alone; the latter two share the installed Bivio's settings and permissions, so quit Bivio before pointing them at a project it has open.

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

A run cleans up after itself. However it ends (passed, failed, Control-C, or its process stopped), it stops the test apps it started, and before it starts it stops test apps an earlier run left when it was killed outright. It tells macOS to forget `build/Bivio.app`, so Spotlight, Open With and the Dock offer only the installed Bivio. A passing suite keeps `results.txt`, its log and its screenshots, not its scratch projects and TeX cache (about 80 MB each); a failing suite keeps everything for debugging. Only the newest 10 runs are kept; folders in `runs/` named by hand are left alone. `./scripts/test-changed.sh --clean` does the same cleanup without running tests. A suite launched directly with `--test` is not cleaned up: quit it and delete its folder yourself.

## Install safely

Quit the running app normally so its delegate saves source. Then:

```sh
./scripts/install.sh
```

The installer refuses while Bivio is running. It updates the Bivio you have rather than adding a copy: it copies the built bundle into a private staging folder, removes extended attributes, signs and verifies it there, then swaps it into `~/Applications/Bivio.app` whole, so no file from the older version stays inside and a failed install leaves the old app as it was. It verifies the installed signature, registers the installed app with macOS and tells macOS to forget `build/Bivio.app`. macOS remembers a privacy permission such as Documents access against how the app is signed. Signed ad hoc, that is a fingerprint of the exact build, which changes with every build, so after an update Bivio asks once more (0.5.3 did, installed in place). To keep permissions across updates, run `./scripts/make-signing-identity.sh` once: it creates a self-signed code-signing identity, "Bivio Local Signing", in your login keychain (the private key can't be exported; nothing leaves the Mac), and from then on the installer signs with it, so every build is `identifier "local.bivio.editor" and certificate leaf = <that certificate>` to macOS. The first install with it asks for your login password once (choose Always Allow) and for Bivio's permissions one last time. The installer refuses to replace the app if the result isn't identified by the certificate. It is only for your own installs: it isn't trusted, isn't a Developer ID, and does nothing for Gatekeeper elsewhere; `BIVIO_SIGNING_IDENTITY` names another identity. Remove it with `security delete-identity -c "Bivio Local Signing"`. Two copies running at once would still take the permission from each other; one-at-a-time launching (above) prevents that. `BIVIO_INSTALL_PATH` can select another destination; the plugin/client expect the standard path unless configured otherwise. Open the updated installed copy and verify the current project and live source through MCP before claiming a successful update. No installer step edits or moves user projects.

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
