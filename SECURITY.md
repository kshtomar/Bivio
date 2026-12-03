# Security model: packages and compilation

LaTeX Workbench compiles documents and installs LaTeX packages from the internet. TeX is a programming language, so every document, and every package a document loads, is code. This file covers what that code could do, what stops it, and what is still trusted. None of these protections depend on the source code being secret.

## Threats

1. **A tampered download.** CTAN's `mirror.ctan.org` redirects to roughly a hundred mirrors run by third parties. A compromised or out-of-date mirror, or a network attacker, could serve different files.
2. **A malicious package or document.** Even a genuine package from TeX Live could be written to cause harm, and so could a document someone sends you. Tectonic's `--untrusted` and TeX Live's `-no-shell-escape` only stop shell commands. They do not stop `\input`/`\openin` reading any file (for example `~/.ssh`) into the PDF, or `\openout` writing anywhere (for example `~/Library/LaunchAgents`). See CVE-2026-105744 (Tectonic in Docling), CVE-2026-85618, CVE-2025-26525 and CVE-2023-32700 (LuaTeX ran shell commands with shell escape off). TeX Live 2026 also dropped `openin_any`. Filters that scan the text are bypassed by `^^2f` escapes, `\csname` and macro-built names, so the defence is not a text filter.
3. **A package installed in place of the one you meant.** This could be a look-alike name, a file shipped by several packages, or a dependency list that pulls in extra packages.
4. **A malicious archive.** Paths with `..` or absolute paths, symbolic links, programs, or a huge download.

## Safeguards

| Threat | Safeguard | Where |
|---|---|---|
| 1 | Every CTAN archive must match the **SHA-512 checksum and byte size TeX Live published** for it (`containerchecksum`/`containersize` in `texlive.tlpdb`), which the bundled catalog carries. A package without them, or a download that differs, is refused before it is unpacked. Which mirror answered doesn't matter: only TeX Live's exact bytes are accepted. | `PackageInstaller.download`, `InstallPolicy.matches`, `scripts/make_catalog.py` |
| 1 | HTTPS only, including every redirect. Ephemeral session (no cookies or cache), TLS 1.2+. The download stops once it passes the expected size. | `ArchiveDownload` |
| 2 | **Every compile runs in a macOS sandbox that denies everything by default.** It can read system folders, the compiler, the project, its output, the package folder, fonts and the TeX installation, and nothing else in your home folder. It can write only the output folder, the temporary folder and the compiler's own cache. It can run only the compiler (for TeX Live, its programs plus `sh`, `perl` and plain Unix tools). It has no network access except for a built-in build after a click on Install. It has no Launch Services, Apple Events or mounting, which are the routes of published escapes from allow-by-default profiles. Paths are passed as parameters, never pasted into the profile. Without `sandbox-exec` the compiler does not run. | `Sandbox.swift`, `Compiler.build` |
| 2 | The SyncTeX helper, which parses files a build wrote, runs in the same kind of sandbox, read-only and without network. | `SyncTeX.query` |
| 2 | Environment variables that redirect code or settings are removed before any tool runs (`DYLD_*`, `TEXMF*`, `TEXINPUTS`, `TECTONIC_*`, `LUA_*`, `PERL5*`, `BASH_ENV`, …). | `Sandbox.cleanEnvironment` |
| 2 | Shell escape stays off for every engine. | `Compiler.build` |
| 3 | Only a click on Install (never the agent bridge or MCP tools) installs anything. Names must be plain `.sty`/`.cls` file names in the catalog or the compiler's bundle. A file shipped by several packages comes from the package named after it. One install brings at most 60 packages. The status line names every package downloaded. | `AppPackages.swift`, `PackageInstaller.install`, `PackageCatalog` |
| 4 | Archive entries are listed first, and any absolute path or `..` refuses the whole archive. tar keeps no owners, permissions, ACLs, flags or extended attributes. Only regular files with plain TeX names are copied, never symbolic links or hidden files. Files are set to mode 644, never executable, and never written over an existing file or one the bundle provides. An archive with a Mach-O or ELF program among its TeX files is refused. | `PackageInstaller.unsafeEntry`, `unpack`, `copyFiles`, `InstallPolicy` |

Failures are closed: any refused check rolls back what the install added.

## Projects and agents

A downloaded project, or an AI agent misled by text in one, could misuse the app's own features. Workbench applies these limits:

- **Agents open only documents.** The agent tool `open_external` opens only PDFs, images and the text-source types. It never opens `.terminal`, `.command`, `.app`, `.workflow`, `.fileloc` or other types macOS runs or launches when opened. Agents can't create such files: new files must be text sources, and renaming keeps the extension.
- **Agents ask before opening a new folder.** `open_project` opens a folder the user hasn't opened in Workbench only after the user agrees in a sheet, whose default button declines. Agents can never open the disk root, the home folder or a folder above it, system folders, hidden home folders (`~/.ssh`) or `~/Library`. Cloud-synced folders inside `~/Library` are the exception.
- **A project stays inside itself.** The main document named in `.workbench/project.json` must be a `.tex` file inside the project. A symbolic link to a file outside the project is neither listed nor opened. Builds go only into a real `.workbench/builds` folder that belongs to the user, never through a link.
- **The agent bridge is private.** It is a Unix socket in a `0700` folder with mode `0600`, accepts only the same user, caps requests at 4 MB and times them out. Any program running as you can still drive it; that is the usual trust boundary for a local app.

## Distribution (download link)

Workbench is distributed as a direct download, not through the Mac App Store. For Gatekeeper to open it without warnings, and for the protections above to mean anything to users, each release needs:

1. **Developer ID signing with the hardened runtime**, including the bundled `tectonic` and `synctex`.
2. **Notarization** by Apple, with the ticket stapled to the app or disk image.
3. **A build from a clean CI runner**, not a developer Mac. That means no tool caches or `/tmp` fallbacks: `scripts/build.sh` currently takes Tectonic from a local cache and may take its package cache from `/private/tmp`. Tectonic should be pinned to an official release and its SHA-256 checked.
4. **An HTTPS download page** that publishes the SHA-256 of each release.
5. **Signed updates**, for example Sparkle with an EdDSA key, if the app updates itself.

The Mac App Store's own sandbox is not required for direct downloads. It would also conflict with how Workbench runs its compilers.

## Open items for review

- **Pinned Tectonic download not yet exercised.** `scripts/build.sh` now fetches the official Tectonic 0.17.0 release for Apple silicon. It checks the archive against the SHA-256 GitHub publishes for it (`a3f1cac7…d45667`) and requires that the archive hold only the `tectonic` program. Before the first release, run `rm -rf build/vendor && scripts/build.sh` once without `TECTONIC_BINARY`, then confirm the app builds and the test suite passes with that binary. Until then, local builds have used `TECTONIC_BINARY` pointing at a Tectonic 0.17.0 from a tool cache on the developer's Mac. Also check, by its SHA-256 or by rebuilding with the release binary, that it matches the official release.
- **Turn on GitHub private vulnerability reporting** for the repository (Settings → Code security), so the reporting route below works.
- **Signing identity and notarization credentials.** `scripts/release.sh` needs a Developer ID Application certificate and a `notarytool` profile. Hardened-runtime signing was checked ad hoc: the compiler, package-installer and SyncTeX suites pass with it.
- **CI first run.** `.github/workflows/ci.yml` hasn't run yet. Check its first run on GitHub's macOS runner, since the window tests and the Swift toolchain version there are untested.
- **Test code ships in the app.** `build.sh` compiles `tests/*.swift` into the app binary. Test entry points run only with `--test` and other test flags, but a release build should leave them out.

## Reporting a vulnerability

Report security issues privately through GitHub's private vulnerability reporting for this repository, not in public issues. Include the steps to reproduce and the version affected.

## What is still trusted

- **TeX Live's maintainers and the catalog in this repository.** The checksum proves a file is the one TeX Live published, not that it is harmless. Harm from a genuine package is limited by the sandbox. The catalog is only as good as the `texlive.tlpdb` it was made from. `scripts/refresh_catalog.sh` refreshes it only from a database TeX Live signed (the key is pinned by fingerprint), recently, and no older than the last one (see `Vendor/TeXCatalog/UPSTREAM.md`). Review catalog diffs like code.
- **Tectonic's package bundle** (`relay.fullyjustified.net`), used only by a build after a click on Install. It comes over HTTPS, but Tectonic does not check each file's hash. Anything it delivers still runs only inside the sandbox.
- **The TeX Live installation on the Mac** (for pdfLaTeX, LuaLaTeX and TeX Live XeLaTeX). Its builds are sandboxed, but they can write TeX Live's per-user cache (`~/Library/texlive`).
- **macOS's `sandbox-exec`, `tar` and PDFKit.** `sandbox-exec` is deprecated but still ships and works in macOS 27. If Apple removes it, builds stop rather than run unconfined. A crafted PDF from a build is displayed by PDFKit in the app process.
- **File names and sizes.** The sandbox allows `stat` anywhere, which path lookups need. A document can therefore test whether a file exists outside the project (and put the answer in its PDF), but it cannot read the file.
- **The vendored SyncTeX parser** (`Vendor/SyncTeX`, 1.31). CVE-2026-63729 is a use-after-free in older parsers triggered by a malformed `.synctex` file. The helper is sandboxed, and should still be updated to the TeX Live 2026 parser.

## Checks

`./scripts/test-changed.sh --only package-installer,compiler,package-catalog,agent-bridge` runs the security tests:

- swapped archives, missing checksums, `../` entries, symbolic links, hidden files, hidden programs, plain HTTP and malformed names are all refused
- `^^`-escaped reads and `\csname openout` writes outside the project fail
- a folder named like a sandbox rule adds no rule
- the network is reachable only for download builds
- every catalog entry carries a checksum
- agents can't open runnable files or folders the user hasn't opened, and are refused system, home and hidden folders
- a main document outside the project, links to outside files and a linked build folder are all ignored or refused
