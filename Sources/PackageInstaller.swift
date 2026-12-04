import CryptoKit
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
///
/// Safeguards on what comes from CTAN (mirrors are run by third parties):
/// - Each archive must match the SHA-512 checksum and size TeX Live published for it, which the
///   bundled catalog carries. A package without them, or a download that differs, is refused
///   before it is unpacked, so a mirror can serve only TeX Live's own files.
/// - Downloads use HTTPS only (redirects included) and stop past the expected size.
/// - Archives with absolute paths or ".." are refused; tar keeps no owners, permissions or
///   extended attributes. Only regular files with plain TeX names are copied, none
///   executable, and never over a file that is already there or that the bundle provides.
/// - Only names that are packages or classes in the catalog or the bundle are installed.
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
        guard InstallPolicy.isRequestable(file) else {
            return InstallOutcome(ok: false, message: "\(file) isn't the name of a LaTeX package or class, so it can't be installed.", added: [])
        }
        let name = (file as NSString).deletingPathExtension
        let fromCTAN = !inventory.offeredFiles().contains(file)
        if fromCTAN {
            guard let folder = compiler.packageFolder else { return InstallOutcome(ok: false, message: "Bivio has no package folder.", added: []) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var added: [(name: String, files: [String])] = []
        var tried = Set<String>()
        // What a test build's log says is missing comes from the package's own code, which
        // could name packages it doesn't need: no install brings more than this many.
        func tooMany(_ more: [CatalogPackage]) -> InstallOutcome? {
            guard added.count + more.count > InstallPolicy.maxPackagesPerInstall else { return nil }
            rollBack(added)
            return InstallOutcome(ok: false, message: "Did not install \(name): it would bring more than \(InstallPolicy.maxPackagesPerInstall) packages with it. Nothing was installed.", added: [])
        }

        // 1. From CTAN: the package and the dependencies TeX Live lists for it.
        if fromCTAN {
            guard let owner = catalog.owner(of: file).flatMap(catalog.package(named:)) else {
                return InstallOutcome(ok: false, message: "No TeX Live package provides \(file). Check the spelling.", added: [])
            }
            let wanted = requiredFromCTAN(owner, tried: &tried)
            if let refused = tooMany(wanted) { return refused }
            switch fetch(wanted, neededBy: owner.n) {
            case .success(let files): added += files
            case .failure(let error): rollBack(added); return InstallOutcome(ok: false, message: error.message, added: [])
            }
        }

        // 2. Load it in a test document. Tectonic fetches bundle files it needs; any file still
        //    missing is traced to its package and fetched from CTAN, a few rounds at most.
        var result = tryLoading(file)
        for _ in 0..<Tuning.Packages.dependencyRounds where !result.success {
            let missing = notFoundFiles(in: result.log)
            var more: [CatalogPackage] = []
            for f in missing {
                guard let owner = catalog.owner(of: f).flatMap(catalog.package(named:)), needsCTAN(owner) else { continue }
                more += requiredFromCTAN(owner, tried: &tried)
            }
            if more.isEmpty { break }
            if let refused = tooMany(more) { return refused }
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

    struct FetchError: Error {
        let message: String
        /// The download arrived but failed verification: no retry advice about the connection.
        var rejected = false
    }

    /// Downloads and unpacks these packages at the same time, then copies their files in.
    private func fetch(_ packages: [CatalogPackage], neededBy: String) -> Result<[(name: String, files: [String])], FetchError> {
        guard !packages.isEmpty else { return .success([]) }
        for p in packages {
            progress(p.n == neededBy ? "Downloading \(p.n)…" : "Downloading \(p.n), needed by \(neededBy)…")
        }
        var unpacked = [URL?](repeating: nil, count: packages.count)
        var errors = [FetchError?](repeating: nil, count: packages.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: packages.count) { i in
            let outcome = download(packages[i])
            lock.lock()
            switch outcome { case .success(let url): unpacked[i] = url; case .failure(let e): errors[i] = e }
            lock.unlock()
        }
        defer { for url in unpacked.compactMap({ $0 }) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        if let i = errors.firstIndex(where: { $0 != nil }), let error = errors[i] {
            let name = packages[i].n
            if error.rejected {
                return .failure(FetchError(message: "Did not install \(name): \(error.message) Nothing was installed. If this keeps happening, \(name) may have changed on CTAN since this copy of Bivio was built, and Bivio needs an updated package catalog.", rejected: true))
            }
            return .failure(FetchError(message: "Could not download \(name) from CTAN: \(error.message) Check your internet connection and try again."))
        }
        // TeX Live puts programs in bin/ and scripts/, never among the files TeX reads.
        for (p, root) in zip(packages, unpacked) where InstallPolicy.containsProgram(root!) {
            return .failure(FetchError(message: "Did not install \(p.n): its TeX files include a compiled program, which a TeX package never needs. Nothing was installed.", rejected: true))
        }
        return .success(zip(packages, unpacked).map { (p, root) in (p.n, copyFiles(from: root!)) })
    }

    /// Downloads <name>.tar.xz, checks it against the catalog's checksum and size, and unpacks it
    /// into a new scratch folder; returns the unpacked root. Nothing is unpacked unless it matches.
    private func download(_ package: CatalogPackage) -> Result<URL, FetchError> {
        let name = package.n
        guard InstallPolicy.isPackageName(name) else {
            return .failure(FetchError(message: "its name isn't a valid TeX Live package name.", rejected: true))
        }
        guard let checksum = package.h?.lowercased(), InstallPolicy.isChecksum(checksum),
              let size = package.z, size > 0, size <= InstallPolicy.maxArchiveBytes else {
            return .failure(FetchError(message: "Bivio's package catalog has no checksum for it, so the download couldn't be verified.", rejected: true))
        }
        let source = archiveURL(name)
        guard source.isFileURL || source.scheme?.lowercased() == "https" else {
            return .failure(FetchError(message: "its address isn't secure (HTTPS).", rejected: true))
        }
        let work = scratch.appendingPathComponent(UUID().uuidString)
        let root = work.appendingPathComponent("unpacked")
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { return .failure(FetchError(message: error.localizedDescription)) }
        let archive = work.appendingPathComponent("\(name).tar.xz")
        func fail(_ error: FetchError) -> Result<URL, FetchError> { try? FileManager.default.removeItem(at: work); return .failure(error) }
        if source.isFileURL {   // a local archive folder (tests)
            do { try FileManager.default.copyItem(at: source, to: archive) } catch { return fail(FetchError(message: "it isn't there.")) }
        } else if let failure = ArchiveDownload(limit: Int64(size)).fetch(source, to: archive) {
            return fail(failure)
        }
        guard InstallPolicy.matches(archive, sha512: checksum, size: size) else {
            return fail(FetchError(message: "the file CTAN sent didn't match the checksum in Bivio's package catalog, so it was discarded. The mirror may be out of date or the file tampered with.", rejected: true))
        }
        if let problem = unsafeEntry(in: archive) { return fail(FetchError(message: "the archive \(problem), so it was discarded.", rejected: true)) }
        return unpack(archive, into: root, work: work)
    }

    /// Why the archive must not be unpacked, if it holds an entry that is absolute or climbs out.
    private func unsafeEntry(in archive: URL) -> String? {
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        list.arguments = ["-tJf", archive.path]
        let pipe = Pipe()
        list.standardOutput = pipe; list.standardError = FileHandle.nullDevice
        do { try list.run() } catch { return "couldn't be read" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        list.waitUntilExit()
        guard list.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return "couldn't be read" }
        for entry in text.split(separator: "\n") where !InstallPolicy.isSafeEntry(String(entry)) {
            return "holds a path outside its own folder (\(entry))"
        }
        return nil
    }

    private func unpack(_ archive: URL, into root: URL, work: URL) -> Result<URL, FetchError> {
        // macOS tar refuses absolute paths, ".." and writes through symbolic links unless -P is
        // given (it isn't). Owners, permissions, ACLs, flags and extended attributes are dropped.
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xJf", archive.path, "-C", root.path, "--no-same-owner", "--no-same-permissions", "--no-acls", "--no-fflags", "--no-xattrs"]
        tar.standardOutput = FileHandle.nullDevice; tar.standardError = FileHandle.nullDevice
        do { try tar.run(); tar.waitUntilExit() } catch { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: error.localizedDescription)) }
        guard tar.terminationStatus == 0 else { try? FileManager.default.removeItem(at: work); return .failure(FetchError(message: "the download was damaged.")) }
        return .success(root)
    }

    /// Copies the files TeX reads (the archive's tex/ and fonts/ folders) flat into the package
    /// folder. Skips files the bundle has (the bundle's copy stays the one used) and files
    /// another package already put there, symbolic links, anything that resolves outside the
    /// unpacked archive, and names that aren't plain TeX file names. Copies are read-only for
    /// others and never executable. Returns the names copied.
    private func copyFiles(from root: URL) -> [String] {
        guard let folder = compiler.packageFolder else { return [] }
        let fm = FileManager.default
        let offered = inventory.offeredFiles()
        let inside = root.resolvingSymlinksInPath().path + "/"
        var copied: [String] = []
        for top in ["tex", "fonts"] {
            let base = root.appendingPathComponent(top)
            guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                let name = url.lastPathComponent
                guard InstallPolicy.isFileName(name), !offered.contains(name),
                      url.resolvingSymlinksInPath().path.hasPrefix(inside) else { continue }
                let target = folder.appendingPathComponent(name)
                guard !fm.fileExists(atPath: target.path), (try? fm.copyItem(at: url, to: target)) != nil else { continue }
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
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

/// The checks a CTAN install applies to names, archives and their entries.
enum InstallPolicy {
    /// Far above any TeX Live package archive the catalog lists; refuses absurd sizes.
    static let maxArchiveBytes = Tuning.Packages.maxArchiveBytes
    /// More than any real package needs (the largest dependency trees are a few dozen).
    static let maxPackagesPerInstall = Tuning.Packages.maxPackagesPerInstall

    /// True when the tex/ or fonts/ folder holds a Mach-O or ELF program.
    static func containsProgram(_ root: URL) -> Bool {
        let magics: [[UInt8]] = [[0xfe, 0xed, 0xfa, 0xce], [0xfe, 0xed, 0xfa, 0xcf], [0xce, 0xfa, 0xed, 0xfe], [0xcf, 0xfa, 0xed, 0xfe],
                                 [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca], [0x7f, 0x45, 0x4c, 0x46]]
        for top in ["tex", "fonts"] {
            guard let walker = FileManager.default.enumerator(at: root.appendingPathComponent(top), includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                let head = (try? handle.read(upToCount: 4)).map { [UInt8]($0) } ?? []
                try? handle.close()
                if magics.contains(head) { return true }
            }
        }
        return false
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    /// A TeX Live package name: letters, digits, "-", "_", "+" (no dots, slashes or spaces).
    static func isPackageName(_ name: String) -> Bool { matches(name, #"\A[A-Za-z0-9][A-Za-z0-9_+-]{0,99}\z"#) }
    /// A file TeX reads, as TeX Live names them: no path, no leading dot, no spaces or quotes.
    static func isFileName(_ name: String) -> Bool { matches(name, #"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,199}\z"#) }
    /// A package or class someone can ask to install (\usepackage / \documentclass).
    static func isRequestable(_ file: String) -> Bool { isFileName(file) && matches(file, #"\.(sty|cls)\z"#) }
    static func isChecksum(_ text: String) -> Bool { matches(text, #"\A[0-9a-f]{128}\z"#) }
    /// A relative path inside the archive: not absolute, no ".." part, no control characters.
    static func isSafeEntry(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
            && !path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }
    /// True when the file is exactly `size` bytes and its SHA-512 is `sha512` (lowercase hex).
    static func matches(_ file: URL, sha512: String, size: Int) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attributes[.size] as? NSNumber)?.intValue == size,
              let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var hasher = SHA512()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == sha512
    }
}

/// Downloads one archive over HTTPS, following redirects only to HTTPS addresses, with no
/// cookies or cache, and stops once more bytes arrive than expected.
final class ArchiveDownload: NSObject, URLSessionDownloadDelegate {
    private let limit: Int64
    private var destination: URL?
    private var failure: FetchFailure?
    private let done = DispatchSemaphore(value: 0)
    typealias FetchFailure = PackageInstaller.FetchError

    init(limit: Int64) { self.limit = limit }

    /// Saves the file at `url` to `destination`; returns why it failed, or nil.
    func fetch(_ url: URL, to destination: URL, timeout: TimeInterval = Tuning.Packages.downloadIdleTimeout, total: TimeInterval = Tuning.Packages.downloadTotalTimeout) -> FetchFailure? {
        self.destination = destination
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = total
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        session.downloadTask(with: url).resume()
        done.wait()
        session.finishTasksAndInvalidate()
        return failure
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if request.url?.scheme?.lowercased() == "https" { completionHandler(request); return }
        failure = FetchFailure(message: "the mirror redirected to an address that isn't secure (HTTPS).", rejected: true)
        task.cancel(); completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            if failure == nil { failure = FetchFailure(message: "the mirror sent more data than the package should have.", rejected: true) }
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard failure == nil, let destination else { return }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            failure = FetchFailure(message: "the server answered \(http.statusCode).")
        } else {
            do { try FileManager.default.moveItem(at: location, to: destination) }
            catch { failure = FetchFailure(message: error.localizedDescription) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil, let error { failure = FetchFailure(message: error.localizedDescription) }
        if failure == nil, let destination, !FileManager.default.fileExists(atPath: destination.path) {
            failure = FetchFailure(message: "no data.")
        }
        done.signal()
    }
}
