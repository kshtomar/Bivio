import Foundation

/// What an install did, for the message under the Install button.
struct InstallOutcome {
    /// The package can now be loaded (with the built-in compiler, or with `engine`).
    let ok: Bool
    let message: String
    /// TeX Live packages put in the package folder, the one asked for first, with their files.
    let added: [(name: String, files: [String])]
    /// Set when the package works only with a TeX Live engine.
    var engine: TeXEngine? = nil
    /// For the Packages view while it stays installed, e.g. "Works only with LuaLaTeX. …".
    var note: String? = nil
}

/// Why a package that was installed still won't load with the built-in compiler.
enum LoadProblem: Equatable {
    case needsEngine(TeXEngine)   // e.g. a LuaTeX-only package
    case needsNewerLaTeX          // written for a newer LaTeX than the bundle's (TeX Live 2022)
    case missingFile(String)      // a file no package in the catalog provides
    case other(String)            // the first error from the test document
}

/// Installs a LaTeX package together with what it needs.
///
/// - When the compiler's package bundle has it, Tectonic fetches its files (and those of every
///   package it loads) into its cache, as before.
/// - Otherwise it comes from CTAN's TeX Live archive: one small .tar.xz per package, already
///   unpacked into the files TeX reads, so nothing has to be generated. Its files go into the
///   package folder, which every engine searches.
///
/// Dependencies come from two places: the packages TeX Live lists for it, and any file a test
/// document that loads it still can't find, traced back to the catalog package that holds it.
/// Bundle-supplied dependencies are fetched by Tectonic while the test document compiles.
/// A package that won't load is taken out again, so a failed install leaves nothing behind.
final class PackageInstaller {
    let catalog: PackageCatalog
    let inventory: PackageInventory
    /// The built-in engine; its packageFolder receives packages from CTAN.
    let compiler: Compiler
    let scratch: URL
    /// Where TeX Live keeps one package's files. mirror.ctan.org redirects to a nearby mirror.
    var archiveURL: (String) -> URL = { URL(string: "https://mirror.ctan.org/systems/texlive/tlnet/archive/\($0).tar.xz")! }
    /// Status lines while it works ("Downloading pkginfograb, needed by codedescribe…").
    var progress: (String) -> Void = { _ in }

    init(catalog: PackageCatalog, inventory: PackageInventory, compiler: Compiler, scratch: URL) {
        self.catalog = catalog; self.inventory = inventory; self.compiler = compiler; self.scratch = scratch
    }

    /// True when the compiler's bundle has none of the package's files, so it must come from CTAN.
    func needsCTAN(_ package: CatalogPackage) -> Bool {
        let offered = inventory.offeredFiles()
        return !package.f.contains(where: offered.contains)
    }

    /// Installs the package or class file (e.g. "codedescribe.sty"). Runs on a background thread.
    func install(file: String) -> InstallOutcome {
        let name = (file as NSString).deletingPathExtension
        let fromCTAN = !inventory.offeredFiles().contains(file)
        if fromCTAN {
            guard let folder = compiler.packageFolder else { return InstallOutcome(ok: false, message: "Workbench has no package folder.", added: []) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var added: [(name: String, files: [String])] = []
        var tried = Set<String>()

        // 1. From CTAN: the package and the dependencies TeX Live lists for it.
        if fromCTAN {
            guard let owner = catalog.owner(of: file).flatMap(catalog.package(named:)) else {
                return InstallOutcome(ok: false, message: "No TeX Live package provides \(file). Check the spelling.", added: [])
            }
            let wanted = requiredFromCTAN(owner, tried: &tried)
            switch fetch(wanted, neededBy: owner.n) {
            case .success(let files): added += files
            case .failure(let error): rollBack(added); return InstallOutcome(ok: false, message: error.message, added: [])
            }
        }

        // 2. Load it in a test document. Tectonic fetches bundle files it needs; any file still
        //    missing is traced to its package and fetched from CTAN, a few rounds at most.
        var result = tryLoading(file)
        for _ in 0..<6 where !result.success {
            let missing = notFoundFiles(in: result.log)
            var more: [CatalogPackage] = []
            for f in missing {
                guard let owner = catalog.owner(of: f).flatMap(catalog.package(named:)), needsCTAN(owner) else { continue }
                more += requiredFromCTAN(owner, tried: &tried)
            }
            if more.isEmpty { break }
            switch fetch(more, neededBy: added.first?.name ?? name) {
            case .success(let files): added += files
            case .failure(let error): rollBack(added); return InstallOutcome(ok: false, message: error.message, added: [])
            }
            result = tryLoading(file)
        }
        if result.success {
            return InstallOutcome(ok: true, message: installedMessage(name, added: added), added: added)
        }

        // 3. It installed but won't load with the built-in compiler.
        let problem = diagnose(result.log, ctanFiles: Set(added.flatMap(\.files)))
        if case .missingFile(let missing) = problem {
            rollBack(added)
            if inventory.offeredFiles().contains(missing) {
                return InstallOutcome(ok: false, message: "Could not download \(missing), which \(name) needs. Check your internet connection and try again.", added: [])
            }
            return InstallOutcome(ok: false, message: "Could not install \(name): it needs \(missing), which no TeX Live package provides.", added: [])
        }
        if !fromCTAN && !inventory.installedFiles().contains(file) {
            return InstallOutcome(ok: false, message: "Could not download \(name). Check your internet connection and try again.", added: [])
        }
        let engine: TeXEngine?
        switch problem {
        case .needsEngine(let e): engine = e
        case .needsNewerLaTeX: engine = .pdflatex
        default: engine = nil
        }
        if let engine {
            // A TeX Live engine on this Mac may load it; keep it if one does.
            if let live = compiler.texLive, live.has(engine), tryLoading(file, engine: engine).success {
                var outcome = InstallOutcome(ok: true, message: installedMessage(name, added: added) + " " + engineNote(name, problem, engine), added: added)
                outcome.engine = engine
                outcome.note = problem == .needsNewerLaTeX
                    ? "Needs a TeX Live compiler: the built-in one's LaTeX is too old for it. Choose one in the Compiler menu above the PDF."
                    : "Works only with \(engine.title). Choose it in the Compiler menu above the PDF."
                return outcome
            }
            rollBack(added)
            let reason = problem == .needsNewerLaTeX
                ? "\(name) needs a newer LaTeX than the built-in compiler has (TeX Live 2022)."
                : "\(name) works only with \(engine.title)."
            let fix = compiler.texLive == nil
                ? " Install TeX Live (MacTeX, from tug.org/mactex), then choose \(engine.title) in the Compiler menu and install it again."
                : " TeX Live on this Mac couldn't load it either."
            return InstallOutcome(ok: false, message: reason + fix, added: [])
        }
        // Some packages stop a bare test document (they want options, a particular class or
        // something in the document) yet work when used properly: keep it, and say what happened.
        if case .other(let error) = problem {
            return InstallOutcome(ok: true, message: installedMessage(name, added: added) + " A test document that loads it stopped with: \(error)", added: added)
        }
        return InstallOutcome(ok: true, message: installedMessage(name, added: added), added: added)
    }

    // MARK: Steps

    /// The package and the dependencies TeX Live lists for it, that must come from CTAN and are
    /// not installed yet. Dependencies the bundle has are left to Tectonic.
    private func requiredFromCTAN(_ start: CatalogPackage, tried: inout Set<String>) -> [CatalogPackage] {
        let installed = inventory.installedFiles()
        var order: [CatalogPackage] = []
        var stack = [start]
        while let p = stack.popLast() {
            guard !tried.contains(p.n) else { continue }
            tried.insert(p.n)
            guard needsCTAN(p) else { continue }
            if p.n != start.n && p.f.contains(where: installed.contains) { continue }
            order.append(p)
            stack += p.dep.reversed().compactMap(catalog.package(named:))
        }
        return order
    }

    struct FetchError: Error { let message: String }

    /// Downloads and unpacks these packages at the same time, then copies their files in.
    private func fetch(_ packages: [CatalogPackage], neededBy: String) -> Result<[(name: String, files: [String])], FetchError> {
        guard !packages.isEmpty else { return .success([]) }
        for p in packages {
            progress(p.n == neededBy ? "Downloading \(p.n)…" : "Downloading \(p.n), needed by \(neededBy)…")
        }
        var unpacked = [URL?](repeating: nil, count: packages.count)
        var errors = [String?](repeating: nil, count: packages.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: packages.count) { i in
            let outcome = download(packages[i].n)
            lock.lock()
            switch outcome { case .success(let url): unpacked[i] = url; case .failure(let e): errors[i] = e.message }
            lock.unlock()
        }
        defer { for url in unpacked.compactMap({ $0 }) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        if let i = errors.firstIndex(where: { $0 != nil }) {
            return .failure(FetchError(message: "Could not download \(packages[i].n) from CTAN: \(errors[i]!) Check your internet connection and try again."))
        }
        return .success(zip(packages, unpacked).map { (p, root) in (p.n, copyFiles(from: root!)) })
    }

    /// Downloads <name>.tar.xz and unpacks it into a new scratch folder; returns the unpacked root.
    private func download(_ name: String) -> Result<URL, FetchError> {
        let work = scratch.appendingPathComponent(UUID().uuidString)
        let root = work.appendingPathComponent("unpacked")
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { return .failure(FetchError(message: error.localizedDescription)) }
        let archive = work.appendingPathComponent("\(name).tar.xz")
        var failure: String?
        let source = archiveURL(name)
        if source.isFileURL {   // a local archive folder (tests)
            do { try FileManager.default.copyItem(at: source, to: archive) } catch { failure = "it isn't there." }
            return failure.map { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: $0)) } ?? unpack(archive, into: root, work: work)
        }
        let done = DispatchSemaphore(value: 0)
        var request = URLRequest(url: source); request.timeoutInterval = 60
        URLSession.shared.downloadTask(with: request) { location, response, error in
            if let error { failure = error.localizedDescription }
            else if let http = response as? HTTPURLResponse, http.statusCode != 200 { failure = "the server answered \(http.statusCode)." }
            else if let location { do { try FileManager.default.moveItem(at: location, to: archive) } catch { failure = error.localizedDescription } }
            else { failure = "no data." }
            done.signal()
        }.resume()
        done.wait()
        if let failure { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: failure)) }
        return unpack(archive, into: root, work: work)
    }

    private func unpack(_ archive: URL, into root: URL, work: URL) -> Result<URL, FetchError> {
        // macOS tar unpacks .tar.xz and refuses paths that climb out of the folder.
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xJf", archive.path, "-C", root.path]
        tar.standardOutput = FileHandle.nullDevice; tar.standardError = FileHandle.nullDevice
        do { try tar.run(); tar.waitUntilExit() } catch { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: error.localizedDescription)) }
        guard tar.terminationStatus == 0 else { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: "the download was damaged.")) }
        return .success(root)
    }

    /// Copies the files TeX reads (the archive's tex/ and fonts/ folders) flat into the package
    /// folder. Skips files the bundle has (the bundle's copy stays the one used) and files
    /// another package already put there. Returns the names copied.
    private func copyFiles(from root: URL) -> [String] {
        guard let folder = compiler.packageFolder else { return [] }
        let fm = FileManager.default
        let offered = inventory.offeredFiles()
        var copied: [String] = []
        for top in ["tex", "fonts"] {
            let base = root.appendingPathComponent(top)
            guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                let name = url.lastPathComponent
                guard !name.hasPrefix("."), !offered.contains(name) else { continue }
                let target = folder.appendingPathComponent(name)
                guard !fm.fileExists(atPath: target.path), (try? fm.copyItem(at: url, to: target)) != nil else { continue }
                copied.append(name)
            }
        }
        return copied.sorted()
    }

    private func rollBack(_ added: [(name: String, files: [String])]) {
        guard let folder = compiler.packageFolder else { return }
        for file in added.flatMap(\.files) where !file.contains("/") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    /// Compiles a two-line document that loads the package (or uses the class). Downloads from the
    /// bundle are allowed: this runs only from an Install click.
    private func tryLoading(_ file: String, engine: TeXEngine = .builtin) -> BuildResult {
        let stem = (file as NSString).deletingPathExtension
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = file.hasSuffix(".cls")
            ? "\\documentclass{\(stem)}\n\\begin{document}\nx\n\\end{document}\n"
            : "\\documentclass{article}\n\\usepackage{\(stem)}\n\\begin{document}\nx\n\\end{document}\n"
        let main = folder.appendingPathComponent("install.tex")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try source.write(to: main, atomically: true, encoding: .utf8)
        } catch { return BuildResult(success: false, pdf: nil, log: error.localizedDescription, seconds: 0, issues: []) }
        return compiler.copy().build(main: main, output: folder.appendingPathComponent("out"), allowDownloads: true, engine: engine)
    }

    private func installedMessage(_ name: String, added: [(name: String, files: [String])]) -> String {
        let extras = added.map(\.name).filter { $0 != name && $0 != catalog.owner(of: name + ".sty") && $0 != catalog.owner(of: name + ".cls") }
        switch extras.count {
        case 0: return "Installed \(name)."
        case 1: return "Installed \(name), plus \(extras[0]), which it needs."
        default: return "Installed \(name), plus \(extras.count) packages it needs: \(extras.joined(separator: ", "))."
        }
    }

    private func engineNote(_ name: String, _ problem: LoadProblem, _ engine: TeXEngine) -> String {
        problem == .needsNewerLaTeX
            ? "It needs a newer LaTeX than the built-in compiler has, so choose a TeX Live compiler, such as \(engine.title), in the Compiler menu to use it."
            : "It works only with \(engine.title): choose it in the Compiler menu to use it."
    }
}

/// Reads a failed test document's log for the reason the package didn't load.
func diagnose(_ log: String, ctanFiles: Set<String>) -> LoadProblem {
    let lower = log.lowercased()
    func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
    if has(#"lua(la)?tex (is )?(required|needed)|requires? lua(la)?tex|(only|must be) (works?|runs?|used|compiled)? ?(with|under) lua(la)?tex|needs lua(la)?tex|directlua.{0,40}undefined"#) {
        return .needsEngine(.lualatex)
    }
    if has(#"pdf(la)?tex (is )?(required|needed)|requires? pdf(la)?tex|(only|must be) (works?|runs?|used|compiled)? ?(with|under) pdf(la)?tex"#) {
        return .needsEngine(.pdflatex)
    }
    if let missing = notFoundFiles(in: log).first { return .missingFile(missing) }
    if has(#"but only release .{0,40} is available"#) { return .needsNewerLaTeX }
    // An undefined command inside the package's own (newer) files: it relies on LaTeX features
    // the bundle's older LaTeX doesn't have.
    let issues = parseIssues(log)
    if issues.contains(where: { ctanFiles.contains(($0.file as NSString).lastPathComponent) && $0.message.lowercased().contains("undefined control sequence") }) {
        return .needsNewerLaTeX
    }
    let first = issues.first.map { "\($0.message) (\(($0.file as NSString).lastPathComponent), line \($0.line))" }
        ?? log.split(separator: "\n").first(where: { $0.hasPrefix("!") || $0.hasPrefix("error:") }).map(String.init)
        ?? "an error"
    return .other(first)
}
