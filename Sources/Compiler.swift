import CryptoKit
import Foundation
import PDFKit

struct BuildResult {
    let success: Bool
    let pdf: URL?
    let log: String
    let seconds: Double
    let issues: [BuildIssue]
    /// True when Stop (UI or agent) ended the build; not a compile error.
    var cancelled: Bool = false
    var failure: BuildFailure? = nil
}
struct BuildIssue {
    let file: String
    let line: Int
    let message: String
    var severity: BuildSeverity = .error
}
/// Tectonic reports "error: main.tex:3: message"; TeX Live engines run with -file-line-error
/// report "./main.tex:3: message".
func parseIssues(_ text: String) -> [BuildIssue] {
    parseBuildDiagnostics(text)
}

/// The TeX engine a project builds with. The built-in one (Tectonic, a XeTeX) ships with the app;
/// the others come from a TeX Live installation on this Mac, such as MacTeX.
enum TeXEngine: String, CaseIterable {
    case builtin, pdflatex, lualatex, xelatex
    var title: String {
        switch self {
        case .builtin: return "XeLaTeX (built-in)"
        case .pdflatex: return "pdfLaTeX"
        case .lualatex: return "LuaLaTeX"
        case .xelatex: return "XeLaTeX (TeX Live)"
        }
    }
    /// The TeX Live program, e.g. "pdflatex".
    var program: String? { self == .builtin ? nil : rawValue }
    var latexmkFlag: String {
        switch self { case .pdflatex: return "-pdf"; case .lualatex: return "-lualatex"; default: return "-xelatex" }
    }
}

/// A TeX Live installation's bin folder (MacTeX's /Library/TeX/texbin, a /usr/local/texlive
/// year, Homebrew, or anything on PATH).
struct TeXLive {
    let bin: URL
    func tool(_ name: String) -> URL? {
        let url = bin.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }
    func has(_ engine: TeXEngine) -> Bool { engine.program.map { tool($0) != nil } ?? true }
    /// The folder a sandboxed build may read and run programs from: the TeX Live root holding
    /// the year folders (so texmf-local is included), else the bin folder's parent. Never the
    /// home folder or anything above it: then only the bin folder itself.
    var installation: URL {
        let real = URL(fileURLWithPath: Sandbox.real(bin), isDirectory: true)
        let parts = real.pathComponents
        var root = real.deletingLastPathComponent()
        if let i = parts.lastIndex(of: "texlive"), i + 1 < parts.count, Int(parts[i + 1]) != nil {
            root = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...i])), isDirectory: true)
        }
        let home = Sandbox.real(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        return root.path.count <= 1 || (home + "/").hasPrefix(root.path + "/") ? real : root
    }
    /// Where it is, for menus: "/Library/TeX/texbin" or "TeX Live 2026".
    var place: String {
        let parts = bin.pathComponents
        if let i = parts.firstIndex(of: "texlive"), i + 1 < parts.count, Int(parts[i + 1]) != nil { return "TeX Live \(parts[i + 1])" }
        return bin.path
    }
    /// The first folder with pdflatex, lualatex or xelatex. BIVIO_TEXLIVE_BIN overrides the
    /// search (tests point it at a stand-in).
    static func find() -> TeXLive? {
        let env = ProcessInfo.processInfo.environment
        if let forced = env["BIVIO_TEXLIVE_BIN"] {
            let live = TeXLive(bin: URL(fileURLWithPath: forced, isDirectory: true))
            return TeXEngine.allCases.contains { $0 != .builtin && live.has($0) } ? live : nil
        }
        let fm = FileManager.default
        var folders = ["/Library/TeX/texbin"]
        for root in ["/usr/local/texlive", "/opt/texlive", NSHomeDirectory() + "/texlive"] {
            let years = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).filter { Int($0) != nil }.sorted(by: >)
            for year in years {
                for platform in ["universal-darwin", "arm64-darwin", "x86_64-darwin", "x86_64-darwinlegacy"] {
                    folders.append("\(root)/\(year)/bin/\(platform)")
                }
            }
        }
        folders += ["/opt/homebrew/bin", "/usr/local/bin"]
        folders += (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in folders {
            let live = TeXLive(bin: URL(fileURLWithPath: folder, isDirectory: true))
            if TeXEngine.allCases.contains(where: { $0 != .builtin && live.has($0) }) { return live }
        }
        return nil
    }
}

final class Compiler {
    let binary: URL
    let cache: URL
    /// Packages Bivio downloaded from CTAN, in one flat folder (Tectonic does not search
    /// subfolders). Both the built-in engine and TeX Live engines look here.
    let packageFolder: URL?
    /// The TeX Live installation for the pdfLaTeX, LuaLaTeX and TeX Live XeLaTeX engines.
    let texLive: TeXLive?
    /// Where TeX Live builds keep their writable cache (TEXMFVAR: LuaTeX's font cache, formats),
    /// one folder per project, in place of TeX Live's own per-user folders. Those
    /// (~/Library/texlive/<year>/texmf-config and texmf-var) are the first places every TeX Live
    /// run searches, so a build that could write them could plant a class or package that later
    /// runs outside the sandbox, in TeX Live used from Terminal or another editor. nil: each
    /// build gets a fresh cache inside its own output folder.
    let texLiveData: URL?
    /// Processor-time limit for each compiler process (see Sandbox.cpuSeconds). nil: the build's
    /// timeout plus 60 seconds, so it never cuts short a build the timeout would allow, yet a
    /// runaway compiler stops by itself even when Bivio isn't there to stop it.
    var cpuSeconds: Int?
    private let lock = NSLock()
    private var process: Process?
    private var cancellationRequested=false
    func prepareForBuild() {lock.lock();cancellationRequested=false;lock.unlock()}
    init(binary: URL, cache: URL, packageFolder: URL? = nil, texLive: TeXLive? = nil, texLiveData: URL? = nil) {
        self.binary = binary; self.cache = cache; self.packageFolder = packageFolder; self.texLive = texLive; self.texLiveData = texLiveData
    }
    /// Same settings, own process: for installs and previews that run beside a build. Their
    /// documents are throwaway, so they keep no TeX Live cache (texLiveData is left out).
    func copy() -> Compiler { Compiler(binary: binary, cache: cache, packageFolder: packageFolder, texLive: texLive) }

    /// True when `previous` is a real folder (not a link), other than this build's output, that
    /// holds this document's .aux as a regular file: what a successful build of it leaves.
    static func canReuse(_ previous: URL, for main: URL, output: URL) -> Bool {
        let fm = FileManager.default
        guard Sandbox.real(previous) != Sandbox.real(output),
              (try? fm.attributesOfItem(atPath: previous.path)[.type]) as? FileAttributeType == .typeDirectory else { return false }
        let aux = previous.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".aux")
        return (try? fm.attributesOfItem(atPath: aux.path)[.type]) as? FileAttributeType == .typeRegular
    }

    /// The TeX Live cache folder for a project: <texLiveData>/<hash of its real path>, so one
    /// project can't leave files there that another project's builds would load. Without
    /// texLiveData, a folder inside this build's output.
    func texLiveVarFolder(project: URL, output: URL) -> URL {
        guard let texLiveData else { return output.appendingPathComponent(".texmf-var", isDirectory: true) }
        let digest = SHA256.hash(data: Data(Sandbox.real(project).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return texLiveData.appendingPathComponent(digest, isDirectory: true).appendingPathComponent("texmf-var", isDirectory: true)
    }
    func cancel() { lock.lock(); cancellationRequested=true;let p = process; lock.unlock(); if p?.isRunning == true { p?.terminate() } }

    private var hasPackageFiles: Bool {
        guard let packageFolder else { return false }
        return !((try? FileManager.default.contentsOfDirectory(atPath: packageFolder.path)) ?? []).isEmpty
    }

    /// Builds only from installed packages. allowDownloads lets Tectonic fetch what the
    /// document needs; the app passes it only after the user clicks Install. TeX Live engines
    /// never download. Every run is sandboxed (see Sandbox): it reads the project (default: the
    /// main file's folder) and writes only `output`.
    ///
    /// `previous` is the output folder of this document's last successful build. The built-in
    /// engine reads its .aux, .toc, .out and similar files (read-only) on the first TeX pass, so
    /// when they come out unchanged it needs no second pass: about half the time of a build.
    /// When they do change (a new section, label or citation), it reruns as before.
    func build(main: URL, output: URL, allowDownloads: Bool = false, timeout: Double = Tuning.Compile.timeout, engine: TeXEngine = .builtin, project: URL? = nil, previous: URL? = nil) -> BuildResult {
        let start = Date()
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            // Each build has a fresh output directory. Failed builds cannot replace a good preview.
            let logURL = output.appendingPathComponent("compiler-output.txt")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            guard Sandbox.isAvailable else {
                let log = "Bivio runs the compiler in a macOS sandbox, and the sandbox tool (\(Sandbox.tool.path)) isn't on this Mac, so it didn't compile.\n"
                try? log.write(to: logURL, atomically: true, encoding: .utf8)
                return BuildResult(success: false, pdf: nil, log: log, seconds: Date().timeIntervalSince(start), issues: [])
            }
            var env = Sandbox.cleanEnvironment(ProcessInfo.processInfo.environment)
            var runs: [(URL, [String])] = []
            var sandbox = Sandbox()
            sandbox.readable = [project ?? main.deletingLastPathComponent()] + (packageFolder.map { [$0] } ?? [])
            sandbox.writable = [output]
            // A private temporary folder for this build, inside its output, in place of the user's
            // shared one (other apps' working files are there). Removed when the build ends.
            let temporary = output.appendingPathComponent(".tmp", isDirectory: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temporary) }
            sandbox.temporary = temporary
            env["TMPDIR"] = temporary.path + "/"; env["TMP"] = temporary.path; env["TEMP"] = temporary.path
            if engine == .builtin {
                guard FileManager.default.isExecutableFile(atPath:binary.path) else {
                    return BuildResult(success:false,pdf:nil,log:"The bundled compiler is missing or not executable: \(binary.path)",seconds:Date().timeIntervalSince(start),issues:[],failure:.launch)
                }
                // --untrusted turns off shell escape and extra search folders. The package folder
                // needs a search folder, so when it holds packages the flag is left out; shell escape
                // stays off, because it is only ever on when asked for with -Z shell-escape.
                // The previous build's folder is a search folder for the same reason.
                var args = ["--synctex", "--keep-logs", "--keep-intermediates", "--outdir", output.path]
                var searchFolders: [URL] = []
                if hasPackageFiles, let packageFolder { searchFolders.append(packageFolder) }
                if let previous, Compiler.canReuse(previous, for: main, output: output) {
                    searchFolders.append(previous); sandbox.readable.append(previous)
                }
                if searchFolders.isEmpty { args.insert("--untrusted", at: 0) }
                for folder in searchFolders { args += ["-Z", "search-path=\(folder.path)"] }
                if !allowDownloads { args.append("--only-cached") }
                runs = [(binary, args + [main.path])]
                env["TECTONIC_CACHE_DIR"] = cache.path
                sandbox.readable += [binary.deletingLastPathComponent(), URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Fonts")]
                sandbox.writable.append(cache)
                sandbox.executables = [binary]
                sandbox.network = allowDownloads
            } else {
                guard let texLive, let program = engine.program, let engineTool = texLive.tool(program) else {
                    let log = "\(engine.title) needs TeX Live, which wasn't found on this Mac. Install MacTeX (tug.org/mactex), or choose XeLaTeX (built-in) in the Compiler menu.\n"
                    try? log.write(to: logURL, atomically: true, encoding: .utf8)
                    return BuildResult(success: false, pdf: nil, log: log, seconds: Date().timeIntervalSince(start), issues: [],failure:.launch)
                }
                env["PATH"] = texLive.bin.path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
                // Packages installed through Bivio, after TeX Live's own folders ("::" stands for
                // them), so TeX Live's copies win: the package folder, then the built-in bundle's files.
                let bundleFolders = ((try? FileManager.default.contentsOfDirectory(at: cache.appendingPathComponent("bundles/data"), includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.map(\.path).sorted()
                let extra = (hasPackageFiles ? [packageFolder!.path] : []) + bundleFolders
                if !extra.isEmpty {
                    env["TEXINPUTS"] = ".::" + extra.joined(separator: ":")
                    if hasPackageFiles { env["OSFONTDIR"] = packageFolder!.path }
                }
                // TeX Live's own files, Bivio's packages and bundle files, the user's TeX folders
                // (read only). The writable cache (TEXMFVAR, e.g. LuaTeX's font cache) is a folder
                // Bivio owns for this project, never TeX Live's per-user folders: see texLiveData.
                sandbox.readable += [texLive.installation, URL(fileURLWithPath: "/Library/TeX")] + bundleFolders.map { URL(fileURLWithPath: $0) } + Sandbox.userTeXFolders
                let texmfVar = texLiveVarFolder(project: project ?? main.deletingLastPathComponent(), output: output)
                try FileManager.default.createDirectory(at: texmfVar, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                env["TEXMFVAR"] = texmfVar.path; env["TEXMFCACHE"] = texmfVar.path
                sandbox.writable.append(texmfVar)
                sandbox.executables = [texLive.installation, texLive.bin]
                sandbox.allowScriptInterpreters = true
                let options = ["-synctex=1", "-interaction=nonstopmode", "-file-line-error", "-no-shell-escape"]
                if let latexmk = texLive.tool("latexmk") {
                    runs = [(latexmk, [engine.latexmkFlag, "-outdir=\(output.path)"] + options.map { "-latexoption=\($0)" } + [main.lastPathComponent])]
                } else {
                    // No latexmk: two runs settle references and the table of contents.
                    let args = options + ["-output-directory=\(output.path)", main.lastPathComponent]
                    runs = [(engineTool, args), (engineTool, args)]
                }
            }
            let cpuLimit = cpuSeconds ?? Int(timeout.rounded(.up)) + Tuning.Compile.processorTimeMargin
            sandbox.cpuSeconds = cpuLimit
            var status: Int32 = 1, timedOut = false, cpuExceeded = false
            for (executable, args) in runs {
                let p = Process()
                let (tool, wrapped) = sandbox.wrap(executable, args)
                p.executableURL = tool
                p.currentDirectoryURL = main.deletingLastPathComponent()
                p.arguments = wrapped
                p.environment = env
                p.standardOutput = handle; p.standardError = handle
                lock.lock()
                if cancellationRequested {
                    lock.unlock()
                    return BuildResult(success:false,pdf:nil,log:"Compilation cancelled before the compiler started.",seconds:Date().timeIntervalSince(start),issues:[],cancelled:true)
                }
                do {try p.run();process=p;lock.unlock()} catch {lock.unlock();throw error}
                while p.isRunning {
                    if Date().timeIntervalSince(start) > timeout { timedOut = true; p.terminate(); break }
                    Thread.sleep(forTimeInterval: Tuning.Compile.checkInterval)
                }
                p.waitUntilExit()
                lock.lock(); process = nil; let stop = cancellationRequested; lock.unlock()
                status = p.terminationStatus
                // Stopped by the kernel at the processor-time limit (SIGXCPU, then SIGKILL).
                if !timedOut && !stop && p.terminationReason == .uncaughtSignal && (status == SIGXCPU || status == SIGKILL) { cpuExceeded = true }
                if timedOut || stop || status != 0 { break }
            }
            lock.lock(); let stopRequested = cancellationRequested; lock.unlock()
            try? handle.synchronize()
            var log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "No compiler output."
            // Tectonic can omit LaTeX warnings from stdout even when --keep-logs writes them.
            // Preserve the final TeX transcript as well, so successful-but-incomplete output
            // (for example undefined references) is visible to both the user and MCP.
            let transcript=output.appendingPathComponent(main.deletingPathExtension().lastPathComponent+".log")
            if let details=try? String(contentsOf:transcript,encoding:.utf8),!details.isEmpty {
                log += "\n──────── TeX transcript (\(transcript.lastPathComponent)) ────────\n\n"+details
            }
            if timedOut { log += "\nCompilation stopped after \(Int(timeout)) seconds. Check for an infinite TeX loop or missing network access.\n" }
            if cpuExceeded { log += "\nCompilation stopped after using \(cpuLimit) seconds of processor time. Check for an infinite TeX loop.\n" }
            let pdf = output.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
            let exists=FileManager.default.fileExists(atPath:pdf.path)
            let readable = !timedOut && status == 0 && exists && (PDFDocument(url:pdf)?.pageCount ?? 0)>0
            let ok = !timedOut && status == 0 && readable
            // A build that finished before Stop landed keeps its successful result.
            let cancelled = stopRequested && !timedOut && !ok
            if cancelled { log += "\nCompilation stopped by request.\n" }
            let failure:BuildFailure? = ok || cancelled ? nil : timedOut || cpuExceeded ? .timeout : status != 0 ? .compiler : !exists ? .missingPDF : .invalidPDF
            if failure == .missingPDF {log += "\nThe compiler finished without producing a PDF.\n"}
            if failure == .invalidPDF {log += "\nThe compiler output is not a readable PDF.\n"}
            return BuildResult(success: ok, pdf: ok ? pdf : nil, log: log,
                seconds: Date().timeIntervalSince(start), issues: cancelled ? [] : parseIssues(log), cancelled: cancelled,failure:failure)
        } catch {
            lock.lock(); process = nil; lock.unlock()
            return BuildResult(success: false, pdf: nil, log: error.localizedDescription,
                               seconds: Date().timeIntervalSince(start), issues: [],failure:.launch)
        }
    }
}
