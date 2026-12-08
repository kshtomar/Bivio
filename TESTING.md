# Bivio validation

## An old disk read can't replace a newer saved edit

Found while validating the PDF import (a Codex session first reproduced it). The check for changes made outside Bivio reads the open file on a background queue; if you typed and saved while that read waited for the main thread, its result looked newer than the editor (nothing was unsaved) and put the old text back. A result is now dropped when the source changed after the read began, and the next check reads again; the folder still counts as answering. `stalled-folders` delivers such a result after a save, with no timing involved: with the revision guard removed it fails ("An old background disk read cannot replace a newer saved edit"), with it the suite passes (8 checks).

## Why a build failed, in a strip above the PDF

A failed build used to say so only in the status line, which isn't on screen, and by opening the build log with the compiler's raw output, so a document could stop compiling unnoticed while you typed. Now a strip above the PDF (black by default, any color in Settings → Compilation, text black or white by contrast) gives the reason, a link to the line and a hint, and stays until a build succeeds; the log opens only from Details or View → Build Log. The wording came from real output: 28 documents with common mistakes compiled with the bundled Tectonic, and all 27 failures got a specific, correct reason (the 28th compiled). `build-failures` now builds 14 of those for real and checks each title and line, checks TeX Live's `file:line:` output (first error, its package, and the count of other places), messages on their own, and in the window: the strip shows the reason without opening the log, its link selects the line, Details opens and closes the log, the strip stays while the document rebuilds, a success, a stop or another project clears it, the Install bar takes its place when packages are missing, it fits at 1000×680 and 1440×900, and the color setting (applied at once, text contrast, Use Black, a damaged value falls back to black). `editor-ui` checks that a mistake typed with Auto Compile on shows its reason in the strip. Planted bugs, one at a time, each failed a suite: the log opening by itself on a failure, or when packages are missing (this one got through at first, so a check was added); the strip never hiding; the strip showing beside the Install bar; the unknown command not named; text contrast inverted; the location link doing nothing; the strip hiding while the document rebuilds; a stopped build keeping a reason; other errors miscounted; the strip surviving a project switch; the color setting not applied; a later error shown in place of the first. A full `--all` run passed all 32 suites (576 checks).

## Updates that keep macOS permissions (local signing identity)

Installing 0.5.3 in place still made macOS ask for Documents access: an ad-hoc signature's designated requirement is the build's cdhash, so every build is a new app to it. `scripts/make-signing-identity.sh` creates a self-signed code-signing identity in the login keychain (non-extractable key, codesign only), and `scripts/install.sh` signs with it when present. Rehearsed first in a throwaway keychain: two different programs signed with one identity got the same requirement, `identifier "…" and certificate leaf = H"…"`, different cdhashes, and each satisfied the other's requirement (`codesign --verify -R`); signed ad hoc, the requirement is the cdhash. Then with the real identity, installing the current build into a scratch folder through the real `install.sh`: signed by "Bivio Local Signing", requirement `identifier "local.bivio.editor" and certificate leaf = H"…"` (this certificate), strict verification passed, and the app started (as a second copy it handed over to the running Bivio and quit). Its code matches the tested build: `__TEXT,__text` is identical, and with signatures removed the executables differ in one byte, the `__LINKEDIT` vmsize that reserves room for the larger signature. The scratch copy was deleted. A full `--all` run passed all 32 suites (529 checks).

## stalled-folders without timing races

After the CI failure below, the whole `stalled-folders` suite was rewritten to give the same result on a slow or busy machine. Each stall now starts with no probe question or change check still running; a stall holds the change check's queue as well as the probe; the test waits for what it expects (autosave reporting, a project opening) instead of a fixed 1.6 s; and its time limits only rule out waiting on the folder (the simulated stall never ends by itself) instead of demanding a fast machine (0.05 s and 0.1 s limits are gone). During the stall the test pauses the timer that starts change checks and starts one itself, so a new check always runs then. Two checks got stricter: the probe must wait its full 0.5 s before giving up, and a change check held at its queue must not finish (one reading the folder on the main thread would). Planted bugs, one at a time, each failed the suite: autosave writing to a stalled folder, a change check reporting the folder answering before reading it (missed until the timer was paused), a change check reading on the main thread, quitting without asking, the probe asking again while a question waits, the probe waiting 4× too long, and opening a project without waiting for its folder. On a slowed-down Mac (the test app at background priority on the efficiency cores, beside low-priority busy loops) the original test failed 1 of 10 runs with CI's error; the rewritten one passed 30 of 30. A full `--all` run passed all 32 suites (529 checks).

## Test runs clean up; installs update in place; a CI race

`scripts/test-changed.sh` left test apps running when a run was killed, kept every suite's scratch TeX cache (about 80 MB each, 2 GB a full run; 87 runs had grown to 33 GB), and left `build/Bivio.app` registered with macOS. Checked by hand: stopping a run with TERM stopped its test app with it; killing a run outright left the app running under launchd, and `--clean` (which the next run also does first) stopped it; a passing suite now keeps 16 KB (results and log); `--clean` cut the existing runs to the newest 10 (208 MB). `scripts/install.sh` now stages, signs and verifies the app in a private folder and swaps it in whole: installing twice into a scratch folder removed a file planted in the first install, verified, matched the build and left no staging folder. CI on `29398f1` failed one `stalled-folders` check: the background change check, which the test didn't stall, finished during the simulated stall and reported the folder answering again. The test now holds that check's queue during the stall and runs one check on purpose; without the hold it fails the same way every time. A full `--all` run with all of this passed all 32 suites (529 checks) and left no test app running.

## One Bivio at a time

On Dec 4 macOS asked for Documents access 42 times in four minutes. An old 0.5.1 build in a worktree had been opened beside the installed 0.5.2; both have the app ID `local.bivio.editor` and ad-hoc signatures, macOS keeps one permission per app ID tied to one signature, and each Allow moved it from one copy to the other (the privacy log showed requests alternating between the two). An ordinary launch now takes a lock in Application Support and hands over to the Bivio holding it, and a build opens the installed copy when that one is as new. New suite: `one-copy` (22, window): which launches are ordinary; the lock names its holder, is freed when the holder is killed, and is never inherited by a helper process (a C control program without close-on-exec kept it); a holder that never writes its ID costs at most the wait; which installed copy a build hands over to; the whole decision against a test lock; and a launch that hands over passes its files on, opens nothing and quits without asking. A full `--all` run passed all 32 suites (529 checks).

## Core fonts and files in the built-in compiler's cache

Built-in builds failed on fonts the seed cache never held (`lmroman9-italic`, `msbm7.pfb`, `cmr5.pfb`, `cmr9`) and on `fontenc.sty`. An audit with `scripts/texcache_audit.py` found the fresh seed held 334 files, lacked 978 of the 1,118 core files, and had 21 fonts with metrics but no glyph file. The warm-up now compiles six probes (every size from 5 to 24.88pt in eight shapes; TU, T1, OT1; Latin Modern and Computer Modern; fontspec; math) and fetches the core list and every font's glyph files. A fresh seed holds 1,466 files and passes `verify`. New suite: `core-fonts` (12, headless): each probe builds offline from the bundled cache and embeds the fonts it asks for, a document using each reported font builds, every core file and glyph file is there, and a newer seed fills in an older cache without replacing anything. `missing-packages` gained two checks: a missing OpenType text font and a missing Type 1 glyph file are offered for Install, which fetches them, and wrapped or xdvipdfmx font reports are read; `install-bar` gained three on naming fonts. A full `--all` run passed all 30 suites (495 checks).

## Selecting several files to drag together

`files` grows to 21 checks: Files allows multiple selection, selecting several rows opens none of them, dragging three selected files moves all three and keeps them selected, and a folder dragged with a file inside it moves once. A full `--all` run passed all 30 suites (490 checks).

## Project folders that stop answering (iCloud Drive)

Watchdog reports from 0.5.0 showed the main thread waiting 80 to 900 s on iCloud Drive in the outside-change check, and 0.5.1 hung at launch in `getxattr` on the project's `.bivio` folder while `xattr` from Terminal hung on the same folder. New suite: `stalled-folders` (7, window), with a probe that blocks until released: the probe gives up within 0.5 s and starts no second question, autosave keeps the edits and saves once the folder answers, the change check runs off the main thread one at a time and still notices new files, opening a project waits then opens, and quitting with unsaved edits asks instead of hanging. A full `--all` run passed all 30 suites (485 checks).

## Files sidebar: drag to move, right-click menu, deleting old builds

New suite: `files` (16, window). Through the table's real drag-and-drop data source: moving a file onto a folder, dropping on or beside a file or below the last row, refusing drags from outside the sidebar, moving within and copying out, a moved folder carrying the open file and staying expanded, a moved main document staying the main document in `.bivio/project.json`, and a name clash leaving both files untouched with a message naming the folder. The right-click menu on a file, a folder and the empty area holds every File menu item once, and New Folder goes into the folder clicked. Build → Delete Old Builds asks first, deletes nothing on Cancel, and keeps only the build in the preview. A full `--all` run passed all 29 suites (478 checks).

## Hang diagnostics, named queues and the agent bridge

Bivio's background work now runs on named serial queues (`Bivio.build`, `Bivio.syncTeX`, `Bivio.agentBridge`, `Bivio.packages`, `Bivio.symbols`, `Bivio.previews`), the agent bridge is event driven with at most 16 open connections, and a watchdog on its own thread writes reports to `~/Library/Logs/Bivio`. New suite: `diagnostics` (9, window): neutral queue names; a thread-count report with the thread table and `sample` call stacks; a report written while the main thread was blocked for 3.5 s; pruning to the newest 10; and 40 idle agent connections holding no threads while a real request is still answered. The app ID is now `local.bivio.editor`, with settings from the earlier ID copied once (`project-storage`).

## Preview hang and Fit PDF to Window

A 0.4.9 hang report (Dec 4) showed every worker thread blocked in PDFKit's automatic form detection (`PDFPageAnalyzerV2` → Vision `VNRecognizeDocumentsRequest`), started each time the preview showed a new PDF; quitting then needed one more thread and hung. A standalone PDFKit program reproduced the pile-up with a 9-page report (24 → 59 threads after 60 fast swaps) and showed that marking pages `didPerformFormDetection` stops it (18 → 22; no Vision frames in a sample). New suite: `preview` (5, window): pages are marked before PDFKit sees them (a control run without the fix failed this check), 40 rapid swaps of the Sample Report don't pile up threads (a coarse guard), a manual zoom survives a rebuild, and Fit PDF to Window refits. A full `--all` run passed all 27 suites (452 checks).

## One settings file (Tuning.swift)

Timings, limits and sizes moved into `Sources/Tuning.swift`, and the MCP server reads its share from the generated `MCP/tuning.json`. Behaviour is unchanged. New suite: `tuning` (11, window). It checks the values' relations, that the app and the bundled MCP server use them, and that the README, `SECURITY.md` and Help text quote the current values. A full `--all` run passed all 26 suites (447 checks), including `agent-bridge`, whose MCP integration tests run the bundled server. Found while testing, not changed: PDFKit resets the preview's zoom range to its defaults when a PDF loads, so the View menu's 25–400% zoom limits don't apply after the first PDF.

## Tab completion and snippet fields

New suites: `snippets` (8, headless) and `snippets-ui` (19, window). A full `--all` run passed 24 of 25 suites (423 of 426 checks). The three failures are in `shortcuts`: the Command-B, Command-I and Command-/ checks that go through the live menu. They need the test window to be the key window. The Mac's screen was locked during the run, and an unmodified `main` build fails the same three checks under the same conditions. Rerun `shortcuts` with the screen unlocked before merging.

The checks cover `\command` + Tab expansion, moving between fields with Tab and Shift-Tab, nesting, ending a snippet when the cursor leaves or the text is replaced, and tab stops in Insert menu snippets. They also cover argument counts from the built-in list, from `\newcommand` definitions and from repeated use, ignoring `\\` line breaks and commented-out uses, and the ranking of completion candidates. The Escape completion list itself (the AppKit popup) is not exercised by a test; its range, candidates and Return handling are.

## Skill synchronization (plugin 0.2.4)

The canonical Bivio skill now documents build feedback, diagnostic severity, runtime failure categories, transcript-only warnings and native spelling behavior/limits. Its generated marketplace copy and installed plugin copy match the maintained source. Skill validation passed for canonical, generated and installed copies; the updated standalone local-testing skill also passed validation.

The supported Codex CLI installed `bivio@bivio-local` version 0.2.4. A read-only smoke check passed with 34 tools, live source hash verification, settings/packages/symbol reads, matching skill contents and a working fallback client. Evidence is under `tests/artifacts/runs/20261202-skill-update/installed-plugin.json`. The app was not restarted or modified for this instruction-only plugin update.

## Build-failure explanations and coverage (0.4.5)

The affected suites passed: `build-failures` (36), `spelling` (30), `compiler` (15), `editor-ui` (11), `window-layout` (99), `compiler-menu` (17), and `agent-bridge` (35): 243 checks, zero failures. Results are under `tests/artifacts/runs/20261202-231559/`. The native failure-output capture was inspected.

Real invalid-command, missing-input, missing-math-delimiter, unclosed-group and first-build failures verify explanations, complete output, source links, preserved/stale previous PDFs, MCP feedback and recovery. Tests also cover warnings that appear only in the TeX transcript, extensionless included-file diagnostics, TeX Live relative paths, missing compiler startup, timeouts, and zero-exit builds with missing or unreadable PDFs. Outside-project diagnostic links are rejected. Existing compiler checks passed with the bundled compiler and real pdfLaTeX, LuaLaTeX and XeLaTeX.

Build feedback includes the final TeX transcript as well as captured compiler output. Unknown errors retain a generic explanation and the original log; these checks do not establish coverage of every package, macro, font or external tool failure.

## LaTeX-aware spelling (0.4.4)

The `spelling` (30), `editor-settings` (14), `synctex-ui` (3), `editor-ui` (11), and `window-layout` (99) suites passed: 157 checks, zero failures. Results are under `tests/artifacts/runs/20261202-230409/`. Tests use isolated projects and preferences with access to the macOS graphics session.

Coverage includes native spelling underlines, automatic rechecking after math delimiter edits, preservation of source/selection/Undo, and exclusions for commands, math, comments, structural arguments, nested definitions, code blocks, URLs and Unicode offsets. A native window capture was inspected. Checking uses macOS dictionaries without automatic source correction; it does not interpret arbitrary TeX macros.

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
- `project-storage`: 6 passing checks (including legacy project-data migration).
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
- The edited UI test document was preserved outside the repository before obsolete test artifacts were deleted. The installed app reopened it using migrated metadata.
- The installed application passed ad-hoc signature verification. It is not notarized for public distribution.

## Repeat the checks

Run `./scripts/test-changed.sh --all` for every suite, or use `--only project-storage,compiler,editor-ui,compiler-menu,agent-bridge` for focused storage/editor integration checks. The runner builds first. Suites and coverage are listed in `tests/TestRegistry.swift`; the built executable prints them with `--list-tests`.

Window tests use isolated preferences, projects and Application Support directories. Package installation tests need network access. MCP integration tests must run against the isolated fixture, never a user's document.

Temporary results are generated under `tests/artifacts/runs/`. Historical test output and old build directories were removed after verification; they are not repository contents. Test output can be regenerated. Keep personal documents outside `tests/artifacts/`.

This suite verifies local editor and compiler behavior, not mathematical correctness of document content, MATLAB execution, public distribution, or exact SyncTeX mapping for every TeX macro.

## PDF reconstruction validation

Six registered suites cover the importer:

- `pdf-import-ocr`: a generated text document is rasterized into a genuine scan without a text
  layer. Import must recover >=95% ordered words against the pre-scan ground truth, preserve page
  count/size, compile real editable source, retain the scan only as a reference asset, and show an
  edit in the compiled PDF. Its font, layout and rendered similarity are reported separately.
- `pdf-import-safety`: hostile metadata, a PDF produced without LaTeX, malformed input,
  existing/symlink destinations, wall-clock timeout, cancellation, staging cleanup, and
  same-size embedded images with different transparency masks. Rebuilt images are compared
  after compilation using their complete decoded RGBA content.
- `pdf-import-ui`: the menu entry, new-project activation, bundled compiler selection,
  normal preview/build behavior, preservation of work edited during import, cancellation,
  and a captured native app screenshot. It uses an isolated app profile.
- `pdf-import-mutations`: eleven independently planted output defects—lost text, reversed
  reading order, extra page, wrong paper size, wrong font size, shifted text, lost image,
  changed image colours, lost vector paths, swapped summation limits, and a flattened fraction.
  Each must trigger the corresponding comparison.
  These are generated-source/PDF mutations, not claims of exhaustive implementation mutation testing.
- `pdf-import`: generated combinations with development seeds 1–12 and held-out seeds
  1001–1008. Both originals and reconstructed projects use `bundledCompiler()` and the
  existing compile sandbox. TikZ must be available in the bundled cache for this suite.
- `pdf-import-text`: six supplemental development combinations (seeds 31–36) exercise text,
  lists, tables, equations and embedded images independently of the graph cases. These do not
  replace the graph corpus or its held-out validation.

`./scripts/test-changed.sh --only pdf-import-text,pdf-import-ocr,pdf-import-safety,pdf-import-ui,pdf-import-mutations,pdf-import`
runs the reconstruction checks. `--all` also covers MCP and every existing app integration.
`BIVIO_SWIFT_OPTIMIZATION=-Onone` is an optional development build setting; normal builds and
final validation default to `-O`. `BIVIO_PDF_IMPORT_DEVELOPMENT=1` restricts the generated suite
for tuning; it must be unset for final validation.

The comparison reports page count and size, ordered text both through PDFium's layout model
and independently through PDFKit, per-page text, matched-word positions and font sizes/styles,
math glyphs and equation-region ink, full image content and placement, vector path/segment counts, and rendered-page
similarity. Ink F1 uses a one-pixel tolerance at 60 dpi; the SSIM implementation samples 8-pixel
windows with ink. Neither is an exact perceptual measure. Rendered PNGs are also inspected.
The equation-region report includes absolute ink F1 and a score allowing a local translation
of up to six PDF points (rounded up to pixels at 60 dpi), separating internal equation layout
from paragraph spacing. Whole-page and word-position metrics retain absolute displacement.
Structural/math metrics use the reconstruction classifier and are supporting evidence, not an
independent proof that inferred LaTeX expresses the original mathematics.

Detailed corpus and mutation measurements are retained in each suite's `results.json` under
`tests/artifacts/runs/`. Do not substitute earlier standalone cross-engine corpus results for
fresh app/bundled-compiler validation. A successful source build does not establish that the
installed app or plugin was updated; installation remains a separately authorized step.

### PDF import development measurements (not final corpus validation)

Before the OCR extension, every runnable non-corpus suite passed: 35 suites, 615 checks, using
normal optimized compilation. After OCR/baseline and heading changes, six affected suites passed
96 checks (OCR, safety, UI, comparison mutations, queue diagnostics, MCP). These are source-build
results; no installed app/plugin was changed.

The generated scan example recovered 98.04% ordered words through independent PDFKit extraction
and 100% layout words, with matching page count/size, 100% matched-word font-size agreement,
0.9971 rendered ink F1 and 0.6570 SSIM. Median matched-word offsets were 0.7000 bp horizontally
and 0.8613 bp vertically. This single clear scan does not establish OCR accuracy on arbitrary
scans, scripts, handwriting or mathematical notation.

The sparse two-image case preserved exact decoded RGBA content, image count and one-page media
size, with image-placement IoU 0.9744, ink F1 0.9999 and SSIM 0.8520. All nine independent planted
output defects were detected in that earlier run. The supplemental six-case development run
then passed 97 checks: matching page counts/sizes and per-page layout words, ordered PDFKit
words 0.9959–1.0000, matched-word font sizes 1.0000, decoded image similarity 1.0000,
whole-page ink F1 0.9037–0.9996 and SSIM 0.6877–0.8257. This exposed and fixed split upright
fraction denominators and list bullets incorrectly influencing paragraph indentation.
Broader generated and held-out fidelity, the required final
`--all` run, and the feature commit remain pending TikZ cache asset approval and validation.
