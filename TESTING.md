# Bivio validation

## Preview menus and page badge (0.4.3)

Localized validation passed `shortcuts` (16), `file-actions` (8), `editor-ui` (11), `window-layout` (99), and `agent-bridge` (35): 169 checks, zero failures. Results are under `tests/artifacts/runs/20261202-221856/`. Superseded footer/button checks were replaced with menu dispatch, zoom/fit, build-log visibility, optional page-badge placement and PDF-integrity checks.

Bivio 0.4.3 and local plugin 0.2.3 were installed. The installed plugin smoke check passed with 34 tools, matching canonical skill instructions and a working fallback client. The current project and source hash were preserved; its PDF is current and the page badge is disabled. The first background relaunch exceeded the bridge startup wait; a subsequent check passed after the app finished launching.

## Sidebar and menu update (0.4.2)

Localized validation on December 2, 2026 passed all seven affected suites: `project-sidebar` (20 checks), `shortcuts` (16), `synctex-ui` (3), `file-actions` (8), `editor-ui` (11), `window-layout` (88), and `agent-bridge` (34): 180 checks, zero failures. Results are under `tests/artifacts/runs/20261202-221008/`. The full suite was stopped in favor of these targeted checks.

The new sidebar checks exercise menu-driven inline file/folder creation, duplicate-name feedback, Escape cancellation, folder expansion, project-boundary validation, Outline collapse, Auto Compile menu state, and the right-aligned main-document star. Native screenshots and the installed app were inspected. Bivio 0.4.2 was installed and signature-verified; its existing project, source hash, and current successful PDF were preserved. The installed plugin smoke check also passed.

## Previous full-suite baseline (0.4.1)

Full suite rerun on December 2, 2026, after merging the legacy histories and consolidating the plugin skill, with MacTeX (TeX Live 2026) installed.
All 20 suites passed, with 308 checks and no failures. Results are under `tests/artifacts/runs/20261202-215115/`.
The rebuilt and installed app versions are 0.4.1; this run rebuilt the app without replacing the installed copy.
The installed local MCP plugin is version 0.2.2. Its read-only smoke check passed, and the production dependency audit reported zero vulnerabilities.

## Results

- `agent-bridge`: 34 passing checks.
- `compiler-menu`: 17 passing checks.
- `compiler`: 15 passing checks (including real pdfLaTeX, LuaLaTeX and XeLaTeX in the sandbox).
- `editor-settings`: 14 passing checks.
- `editor-ui`: 11 passing checks.
- `file-actions`: 8 passing checks.
- `install-bar`: 5 passing checks.
- `missing-packages`: 3 passing checks.
- `package-browser`: 33 passing checks.
- `package-catalog`: 2 passing checks.
- `package-descriptions`: 1 passing checks.
- `package-installer`: 11 passing checks.
- `package-reading`: 5 passing checks.
- `project-storage`: 6 passing checks (including the LaTeX Workbench → Bivio migration).
- `shortcuts`: 16 passing checks.
- `symbols-ui`: 19 passing checks.
- `symbols`: 5 passing checks.
- `synctex-ui`: 3 passing checks.
- `synctex`: 5 passing checks.
- `window-layout`: 95 passing checks.

## Migration and installed-app verification

- Legacy `.folio` data moves to `.bivio` when a project opens. Tests cover preservation of the main document, compiler choice and nested recovery files, repeat opens, compatible merges, conflicting manifests and symbolic-link rejection.
- The MCP project boundary rejects both new and legacy internal directories.
- The updated installed plugin exposes 34 tools; read-only smoke checks verified live source hashes, settings, shortcuts, symbols, packages, the plugin skill matching canonical source, and its bundled fallback client. The duplicate standalone skill has been archived outside skill discovery.
- The edited UI test document was preserved at `~/Documents/LaTeX Projects/Bivio Scratch` before obsolete test artifacts were deleted. The installed app reopened it using migrated metadata.
- The installed application passed ad-hoc signature verification. It is not notarized for public distribution.

## Repeat the checks

Run `./scripts/test-changed.sh --all` for every suite, or use `--only project-storage,compiler,editor-ui,compiler-menu,agent-bridge` for focused storage/editor integration checks. The runner builds first. Suites and coverage are listed in `tests/TestRegistry.swift`; the built executable prints them with `--list-tests`.

Window tests use isolated preferences, projects and Application Support directories. Package installation tests need network access. MCP integration tests must run against the isolated fixture, never a user's document.

Temporary results are generated under `tests/artifacts/runs/`. Historical test output and old build directories were removed after verification; they are not repository contents. Test output can be regenerated. Keep personal documents outside `tests/artifacts/`.

This suite verifies local editor and compiler behavior, not mathematical correctness of document content, MATLAB execution, public distribution, or exact SyncTeX mapping for every TeX macro.
