# LaTeX Workbench test environment — December 2, 2026

Installed app: `/Users/kshitij.tomar/Applications/LaTeX Workbench.app`.

## How the tests are organised (read this first)

Each test suite lives in its own file in `tests/` and covers specific source files. The list, with the files each suite covers, is in `tests/TestRegistry.swift`; the built app prints it with `--list-tests`.

| Suite | Kind | Covers |
|---|---|---|
| compiler | headless | `Sources/Compiler.swift`, `Examples/Assignment 4/` (also the package folder and the TeX Live engines, with a stand-in TeX Live) |
| missing-packages | headless (network) | `Sources/Packages.swift` |
| package-catalog | headless (network) | `Sources/PackageCatalog.swift`, `Vendor/TeXCatalog/`, `scripts/make_catalog.py` |
| package-installer | headless (network) | `Sources/PackageInstaller.swift`, `Sources/PackageCatalog.swift`, `Sources/Packages.swift`, `Vendor/TeXCatalog/` |
| package-descriptions | headless | `Sources/PackageDescription.swift` |
| synctex | headless | `Sources/SyncTeX.swift`, `Vendor/SyncTeX/` |
| synctex-ui | window | `Sources/SyncTeX.swift`, `Sources/Editor.swift` |
| file-actions | window | `Sources/FileActions.swift` |
| editor-ui | window | `Sources/App.swift`, `Sources/Editor.swift`, `Examples/Welcome/` |
| window-layout | window | `Sources/App.swift`, `Sources/Layout.swift`, `Sources/Editor.swift`, `Sources/ActivityBar.swift`, `Sources/CompilerMenu.swift` |
| compiler-menu | window | `Sources/CompilerMenu.swift`, `Sources/Compiler.swift`, `Sources/App.swift` |
| install-bar | window | `Sources/AppPackages.swift`, `Sources/Packages.swift`, `Sources/PackageInstaller.swift` |
| package-browser | window (network) | `Sources/PackageBrowser.swift`, `PackageDescription.swift`, `PackageCatalog.swift`, `AppPackages.swift`, `ActivityBar.swift`, `PackageInstaller.swift` |
| agent-bridge | bridge (node) | `Sources/AgentAPI.swift`, `Sources/AgentBridge.swift`, `MCP/` |

Changes to `Sources/main.swift`, `tests/TestKit.swift`, `tests/TestRegistry.swift`, `scripts/build.sh` or `scripts/test-changed.sh` run every suite, as does a change to app code that no suite claims.

Run only what a change affects (needs git):

```sh
scripts/test-changed.sh              # since the last commit: staged, unstaged and new files
scripts/test-changed.sh main         # since another revision
scripts/test-changed.sh --dry-run    # list the suites without running them
scripts/test-changed.sh --all        # everything
scripts/test-changed.sh --only compiler,synctex
```

One suite by hand: `"build/LaTeX Workbench.app/Contents/MacOS/LaTeXWorkbench" --test compiler tests/artifacts/compiler`. Window suites open the app with their own settings store and a scratch Application Support folder inside their results folder, so they never touch your projects, packages or preferences, and they quit when done. The bridge suite opens a fixture project and the script runs `node MCP/tests/integration.mjs` against it. Results: `tests/artifacts/runs/<time>/<suite>/results.txt` and `<suite>.log`.

The older one-off flags described below (`--self-test`, `--package-image-test`, `--synctex-test`, `--ui-self-test`, `--layout-self-test`, `--sync-ui-test`, `--file-action-test`) were replaced by these suites; the sections below are kept as a record of what was checked when.

## Compiler and PDF integration

Executed the built app's `--self-test` command with the bundled compiler and package cache, with network downloads disabled. All checks passed:

- Compile a project in a path containing spaces.
- Resolve a relative `input` file and render Unicode text into a PDF.
- Change an included file and verify the new text in the generated PDF.
- Reject an undefined command and parse its file and line number, including input names without `.tex` suffixes.
- Preserve an earlier successful PDF after a later build fails.
- Terminate a runaway TeX loop using the timeout.
- Compile the complete assignment and MATLAB listings offline, verify at least seven pages, and verify unchanged source bytes.

Evidence: `tests/artifacts/compiler-tests-C9D07C02-6213-4138-BDC6-2B1239EAA45A/`.

Repeat on this Mac:

```sh
"$HOME/Applications/LaTeX Workbench.app/Contents/MacOS/LaTeXWorkbench" --self-test "$PWD/tests/artifacts"
```

Native PDFKit tests require access to the macOS graphics session.

## Running native app integration

Executed the installed `.app` with `--ui-self-test` and a dedicated test project. All checks passed:

- Native window opens a local project and displays a compiled PDF.
- Editor input automatically saves and appears in the PDF.
- An invalid command exposes diagnostics and keeps the successful PDF.
- Error navigation selects the offending line.
- Fixing the command automatically recovers the preview.
- An external edit reloads the editor and refreshes the PDF.
- Document outline is populated; exported PDF reopens with the expected text.

Evidence: `tests/artifacts/ui/ui-test-results.txt` and `tests/artifacts/ui/exported.pdf`.

The running app was also inspected through macOS accessibility and a screenshot. The source editor, syntax colors, project list, document outline, PDF text, Auto/Offline controls, export control, and successful build status were present. A subsequent edit made while the app remained open was preserved.

## Packaging

The installed bundle's ad-hoc signature passes `codesign --verify --deep --strict`. The compiler links only to system libraries/frameworks and is included in the app. The package seed is included and copied to LaTeX Workbench's own writable cache at first launch. The original assignment report remains outside the test-copy workflow.

## Suggested hands-on check

1. Open LaTeX Workbench, then File → Open Assignment 4 Test Copy.
2. Change a blue observation placeholder to your own text.
3. Leave Auto checked and see the PDF refresh after you pause.
4. Temporarily introduce an invalid command; inspect the error, then undo it.
5. Export the PDF.

The MATLAB code in the assignment is not executed or verified by LaTeX Workbench. LaTeX Workbench compiles the LaTeX report and includes those source listings.

## UI repair and export checks (version 0.2)

The original layout failed 15 regression checks. Its sidebar content started 150–590 points from the left edge and file labels were restricted to a 133-point scroll area. The repaired layout places the sidebar at the left edge, gives it a usable width, and keeps editor and PDF controls inside their panes.

Current evidence: `tests/artifacts/ui-v4/layout-results.txt`. All checks pass at 1440×900 and 1000×680, with build output shown and hidden. Extra checks cover trailing newlines, wrapped source lines, monotonically positioned gutter labels, and first-character visibility (no sideways scrolling under the gutter).

Current interaction evidence: `tests/artifacts/ui-v4/ui-test-results.txt`. It exercises the actual Export PDF control, verifies `main.pdf` beside `main.tex`, and checks that a subsequent unsaved edit is rebuilt and included with Auto disabled. A manual accessibility click on the installed app's Export PDF button also showed the exact project-folder destination. Earlier export evidence was only a direct file-copy check; this supersedes that check.

## Package installation and images

Evidence: `tests/artifacts/package-image-tests-8446E483-6410-4E04-9ADC-36FBD14D154E/`.

- An uncached enumitem package fails with a clear diagnostic in Offline mode.
- With downloads enabled, the package is downloaded and a PNG figure compiles.
- The same package subsequently works offline, alongside PNG and PDF figures.
- Read-back verification found a PDF image XObject on the first output and both image and form XObjects in the two-page output.

Native screenshot inspection found and led to a repair for source text being horizontally clipped under the gutter. The live screenshot tool intermittently returns Stage Manager thumbnails; those thumbnails are not accepted as full-size visual evidence. Full live screenshots confirmed the source starts to the right of its separate gutter. Native NSView captures omit some composited PDF/chrome content and are used only for editor geometry. OS window capture failed and was not counted as evidence. The final normal app was inspected through the live screenshot tool.


## Source ↔ PDF navigation

SyncTeX parser sources are pinned to upstream commit `04cf8e3e8665ff203248d7af78ee1129afbc1b64`. Build commands compile the standalone client with system zlib and include its license. No complete TeX distribution is required.

Mapping evidence: `tests/artifacts/synctex-mapping/`. Tests compile a fresh two-page project with Unicode and spaces in its path, then verify source→page→source round trips for both the main file and an included file. A repeated word on page two maps to its included source, and an absent source produces no false mapping.

Interaction evidence: `tests/artifacts/synctex-ui/sync-ui-results.txt`. Native mouse-down/up events exercise a source double click and PDF triple click, including the second occurrence of a repeated word on one line. They verify included-file selection, matching sidebar selection, and saving/rebuilding a changed word with Auto off before jumping. The accompanying layout results pass at normal/minimum sizes, light/dark appearances and both attached displays. Query traces are emitted only when running the explicit SyncTeX UI test flag.

The reverse-navigation test found path normalization changing `/private/tmp` to `/tmp`; SyncTeX requires its recorded input spelling. The app preserves compiler paths and supports a resolved-symlink fallback on forward queries. Stale asynchronous query results are discarded after edits, project switches or new builds.

Keyboard alternatives are Navigate → Show Cursor in PDF (⌘J) and Show PDF Selection in Source (⇧⌘J). Generated text, macros and math can map to a containing line/box; literal prose is refined within compiler-mapped boxes rather than by searching globally. A stale reverse click rebuilds and asks for a new click against the updated PDF.

To rerun focused mapping checks:

```sh
"build/LaTeX Workbench.app/Contents/MacOS/LaTeXWorkbench" --synctex-test /private/tmp/workbench-sync-evidence
```

UI suites must use a dedicated review bundle identifier and new disposable output folders. Never rerun them in a project containing the user's edits.

Final export/editing regression evidence: `tests/artifacts/final-regression/ui-test-results.txt` and `layout-results.txt`. All editor, autosave, error/recovery, external-edit, export and layout checks passed after adding navigation.

## Exported PDF in Files

Evidence: `tests/artifacts/export-sidebar/ui-test-results.txt`. The full editing/export regression suite passes with `Report Draft.tex`, including export of its matching `Report Draft.pdf`, immediate sidebar refresh without duplicates, exclusion of hidden internal builds and PDFs from the main-document picker, and persistence after reopening the project. The source editor remains intact when opening a PDF. A live accessibility click on the PDF row opened that exact disposable PDF in macOS Preview, whose document URL and rendered text were inspected.

## Simplified window chrome

Removed the in-window project header and Open/New Project buttons; native File menu actions and ⌘O/⌘N remain. Removed the general status label from the visible footer, including export paths, save/compile and navigation messages. The cursor position remains at the right. Build diagnostics are available in Build Log. `tests/artifacts/window-cleanup/results.txt` verifies normal/minimum layout and both displays. The native File menu and absence of removed controls/status text were inspected through live accessibility.

## File context menus and metadata

Evidence: `tests/artifacts/file-actions/file-action-results.txt`. Checks cover right-click target identity independent of selected source, PDF metadata readback, PDF rename and extension preservation, export tracking, duplicate contents and unique names, collision/path-escape rejection, text metadata, and main-source rename with pending edits followed by compile/export under the new stem. All pass. Live UI checks right-clicked the PDF row, inspected File Info, and used the native Rename prompt to rename a disposable PDF to `UI Renamed.pdf`; the sidebar updated while the source stayed open.

## Image files in the sidebar

Evidence: `tests/artifacts/image-sidebar/file-action-results.txt`. PNG/JPG/JPEG fixtures, nested paths, uppercase extensions, external image additions, hidden-file/directory exclusion, source-preserving Preview routing, image rename, binary preservation and File Info all pass. Existing PDF/file-action tests also pass. Live UI inspection confirmed image rows and photo icons; opening `figures/plot.PNG` from the sidebar was verified by Preview's exact document URL and image view.

## Packages install only when Install is clicked

Builds always pass `--only-cached` to Tectonic; only the Install button allows a download. `--package-image-test` checks that a build with an uninstalled `enumitem` fails without downloading it, that the project scan lists it (skipping comments, `\%` and macro names) and flags a misspelt `enumitm` as not offered by the compiler, and that Install then downloads it and the next build reuses it. `--self-test` and `--synctex-test` still pass. `tests/artifacts/install-bar/layout.txt` (77 PASS) checks the Install bar's position, button count and Offline state, with screenshots `install-bar.png` and `install-bar-offline.png`. A live compile through the agent bridge on a throwaway project returned `missing_packages` for enumitem, siunitx and the misspelt enumitm, and the user's package cache was unchanged. The Install button was not clicked in the live app, to leave that cache untouched; the download it triggers is the path covered by `--package-image-test`.

## Package browser, one-window viewing and Delete

- `--package-image-test`: the bundled catalog loads (3,950 entries); `longtable` is found inside `tools`, exact names rank first, searches by description and topic work, nonsense finds nothing; Install of one package (`siunitx`) downloads it alone into a throwaway cache copy and cleans up its test document.
- `--layout-self-test` (`tests/artifacts/package-browser/layout.txt`, 91 PASS): Packages opens in the main window (no new window) and covers exactly the editor area; the details show only the selected package; buttons fit at the minimum window size; Install follows Offline; Add to Document inserts one `\usepackage` line, refuses a duplicate, and undoes; the left bar's Editor and Packages options each switch with one click, Editor is selected at start, clicking the selected option keeps its view, and Editor returns focus to the source (103 PASS after the Editor/Packages bar was added). Screenshots: `editor-packages-bar-editor.png`, `editor-packages-bar-packages.png`. Screenshots: `packages-longtable.png`, `packages-tcolorbox.png`.
- `--ui-self-test` (`tests/artifacts/ui-one-page`): clicking a PDF in Files shows it in the preview pane of the same window without touching the source; Back to Document PDF restores the compiled PDF.
- `--file-action-test` (`tests/artifacts/file-delete`): Delete is in the right-click menu and acts without a dialog; files go to the Trash (the test removes its own trashed fixtures); a deleted PDF that was on show leaves the preview; deleting the open non-main .tex discards its edits and returns to the main document. All other file-action checks still pass.
- `--self-test` and `--synctex-test` pass. A catalog bug found by the tests (pre-release `latex-*-dev` copies ranking above the real packages) was fixed in `scripts/make_catalog.py`.

## Header alignment and the Editor/Packages icons

`tests/artifacts/alignment/layout.txt` (124 PASS): the Files, editor and preview header lines sit at one height at every tested window size (all three 48 pt headers end at the same y); the Editor and Packages options are icon-only, 38 × 38 pt, centred in the bar, with the Editor icon level with the pane headings and no empty band above it. Earlier attempts used NSButton, whose built-in alignment padding made the highlight 47.5 pt tall; the options are now a small fixed-size view (`ActivityTab` in `Sources/Layout.swift`).

## Install/Uninstall in Packages, import command, LaTeX in descriptions

- Offline was removed: builds always use installed packages only, and Install (in Packages or the Install bar) is the only way to download.
- `--package-image-test`: the install ledger records siunitx after Install (and ignores a file no package owns), persists, and never lists shipped packages such as amsmath; Uninstall removes exactly siunitx.sty, refuses names with a path, and a later build of a document using siunitx stops and lists it as missing again. Description parsing turns `\usepackage[opt]{foo}` into code, `\LaTeX{}` into "LaTeX", `\$5` into "$5", `$Id$` into code only, and `$…$` into maths; maths and drawing commands such as `\fbox{boxed}` render to images while `\label{…}` and undefined macros fall back to code; the laid-out text puts each piece of LaTeX on its own line with its result on the next; nothing downloads while rendering.
- `--layout-self-test` (`tests/artifacts/uninstall-previews`, 128 PASS): shipped packages show the green check right after the name and no Uninstall; packages recorded as installed with Install show Uninstall (checked with a scratch ledger, nothing removed); not-installed packages show no check; 12many shows two compiled previews; pdfmarginpar and tblnotes put each command on its own line. Screenshots: `packages-12many.png`, `packages-tblnotes.png`, `packages-pdfmarginpar.png`, `packages-uninstall.png`.

## Centred examples in descriptions

`tests/artifacts/centred-examples/layout.txt` (129 PASS): 12many's two maths examples are centred code with the typeset result centred beneath, with no arrow; pdfmarginpar and tblnotes keep code-only commands inline in their sentences. `--package-image-test` checks the exact text layout (code line, result line, sentence carries on; inline chip for `\usepackage{x}`). Screenshots: `packages-12many.png`, `packages-tblnotes.png`.


## Local MCP and Codex skill

Final evidence is in `tests/artifacts/mcp-final/`. `integration.json` records a real official-SDK client talking to the running review app through stdio and its private Unix socket. It verifies all 23 advertised tools, live unsaved reads, hash/range/session conflicts, outside-project and symlink rejection, file/main-document operations, compile failures and recovery, stale-export refusal, PDF readback, SyncTeX round trips and prompt cancellation (under five compiler seconds, rather than a timeout).

`installed-plugin.json` verifies startup using the actual installed plugin's `.mcp.json` command and working directory, tool discovery and read-only calls to the user's running installed app, a live source hash, and identical standalone/plugin skill instructions. The native Codex plugin catalog reports version 0.1.2 installed and enabled. The standalone skill passes the skill-creator validator and its fallback script discovers/calls the same tools. The current compiler regression suite passes all 10 checks, including before-start and running-build cancellation, offline compilation, figures, the unchanged assignment, and TeX Live engine arguments. No user's source file was edited by the installed-app smoke check.

The current chat's tool namespace may not refresh after plugin installation; this is distinguished from installation and server startup. The deterministic MCP client in the installed skill works in the existing chat, and native plugin tools can be loaded by a new chat selecting the plugin. UI screenshots remain useful for layout verification and are not replaced by these API checks.

## Symbols recognition and insertion

`symbols` checks catalog metadata, preprocessing invariance, cancellation, search and a fixed spread of 82 held-out preprocessed drawings. It placed the expected command in the first ten alternatives for 67/82 fixtures (36 first, 62 first five). This measures the upstream processed representation; it is not an end-to-end handwriting accuracy estimate.

`symbols-ui` passes 19 checks: actual drawing mouse events (infinity ranked first), insertion into text and existing math, Undo, stale-anchor protection, Packages/Editor navigation, minimum and large window geometry, build-log resizing, light/dark appearance, saving and successful compilation of the inserted commands. `window-layout` passes 95 regression checks, including both connected displays. Final reports and inspected native-view screenshots are in `tests/artifacts/symbols-final/`. These view captures are distinguished from full compositor screenshots.

## Default shortcuts and package reading size

Final shortcut checks: `tests/artifacts/runs/20261202-183758/shortcuts/` (16 passed). Defaults match the documented Overleaf Mac bindings for bold, italic, comment toggling and compile; native menu-event tests verify editing, Undo and compilation. Recording tests cover reserved Command-Q capture, duplicate/save conflicts, Escape, custom assignment persistence, restoring defaults and protecting source while Settings has focus.

`tests/artifacts/runs/20261202-183701/` holds passing package-reading (5), editor-settings (14), package-descriptions (1), window-layout (95), and compiler-menu (17) checks. Package size updates the current description independently of source size, persists in preferences, and scales rendered math attachments. Settings panes and their assigned shortcut/read-size values were verified in the installed app through live accessibility inspection. Compositor screenshot capture still returned a Stage Manager thumbnail; native test captures were inspected separately. Installed bundle signature verified; live MCP source hash matched before and after installation.

## MCP feature parity and build workflow

Current native/MCP verification: `tests/artifacts/runs/20261202-184842/`. Shortcuts (16), package-reading (5), editor-settings (14), compiler (10), symbols (5) and agent-bridge (21) checks passed. The bridge test discovers 34 tools using the official SDK and exercises preferences/conflict guards, shortcut assignment/conflicts/reset, offline catalog lookup, hash/range-checked command/symbol insertion, offline stroke recognition and view activation, plus the existing source/file/build/export/SyncTeX and cancellation regressions. No real user's project is used by this integration test.

The installed plugin 0.2.0 is launched from its actual cached `.mcp.json` in the installed smoke test. Its 34-tool discovery, read-only Settings/shortcut/symbol/package calls, live source hash and canonical/standalone/plugin skill consistency are verified separately. The app's installed signature is verified. Skill-creator validation passed. The installer was tested to refuse replacement while the app is running, then installed the app after normal save-and-quit. Build workflow and feature/API/skill completion requirements are documented in `BUILDING.md`.
