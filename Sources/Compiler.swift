import Foundation

struct BuildResult {
    let success: Bool
    let pdf: URL?
    let log: String
    let seconds: Double
    let issues: [BuildIssue]
    /// True when Stop (UI or agent) ended the build; not a compile error.
    var cancelled: Bool = false
}
struct BuildIssue {
    let file: String
    let line: Int
    let message: String
}
func parseIssues(_ text: String) -> [BuildIssue] {
    let regex = try! NSRegularExpression(pattern: #"(?:error|warning): (.*?):(\d+): (.*)"#)
    return text.components(separatedBy: .newlines).compactMap { line in
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        return BuildIssue(file: ns.substring(with: m.range(at: 1)), line: n,
                          message: ns.substring(with: m.range(at: 3)))
    }
}
final class Compiler {
    let binary: URL
    let cache: URL
    private let lock = NSLock()
    private var process: Process?
    private var cancellationRequested=false
    func prepareForBuild() {lock.lock();cancellationRequested=false;lock.unlock()}
    init(binary: URL, cache: URL) { self.binary = binary; self.cache = cache }
    func cancel() { lock.lock(); cancellationRequested=true;let p = process; lock.unlock(); if p?.isRunning == true { p?.terminate() } }
    /// Builds only from installed packages. allowDownloads lets Tectonic fetch what the
    /// document needs; the app passes it only after the user clicks Install.
    func build(main: URL, output: URL, allowDownloads: Bool = false, timeout: Double = 120) -> BuildResult {
        let start = Date()
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            // Each build has a fresh output directory. Failed builds cannot replace a good preview.
            let logURL = output.appendingPathComponent("compiler-output.txt")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            let p = Process()
            p.executableURL = binary
            p.currentDirectoryURL = main.deletingLastPathComponent()
            p.arguments = ["--untrusted", "--synctex", "--keep-logs", "--keep-intermediates", "--outdir", output.path]
            if !allowDownloads { p.arguments!.append("--only-cached") }
            p.arguments!.append(main.path)
            var env = ProcessInfo.processInfo.environment
            env["TECTONIC_CACHE_DIR"] = cache.path
            p.environment = env
            p.standardOutput = handle; p.standardError = handle
            lock.lock()
            if cancellationRequested {
                lock.unlock()
                return BuildResult(success:false,pdf:nil,log:"Compilation cancelled before the compiler started.",seconds:Date().timeIntervalSince(start),issues:[],cancelled:true)
            }
            do {try p.run();process=p;lock.unlock()} catch {lock.unlock();throw error}
            var timedOut = false
            while p.isRunning {
                if Date().timeIntervalSince(start) > timeout {
                    timedOut = true; p.terminate(); break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            p.waitUntilExit()
            lock.lock(); process = nil; let stopRequested = cancellationRequested; lock.unlock()
            try? handle.synchronize()
            var log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "No compiler output."
            if timedOut { log += "\nCompilation stopped after \(Int(timeout)) seconds. Check for an infinite TeX loop or missing network access.\n" }
            let pdf = output.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
            let ok = p.terminationStatus == 0 && FileManager.default.fileExists(atPath: pdf.path)
            // A build that finished before Stop landed keeps its successful result.
            let cancelled = stopRequested && !timedOut && !ok
            if cancelled { log += "\nCompilation stopped by request.\n" }
            return BuildResult(success: ok, pdf: ok ? pdf : nil, log: log,
                seconds: Date().timeIntervalSince(start), issues: cancelled ? [] : parseIssues(log), cancelled: cancelled)
        } catch {
            lock.lock(); process = nil; lock.unlock()
            return BuildResult(success: false, pdf: nil, log: error.localizedDescription,
                               seconds: Date().timeIntervalSince(start), issues: [])
        }
    }
}
