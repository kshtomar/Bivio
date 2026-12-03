import Foundation

/// A package, class or other TeX file a document needs that the compiler cache does not hold.
struct MissingPackage: Equatable {
    let name: String      // what the user wrote, e.g. "tcolorbox"
    let file: String      // what TeX looks for, e.g. "tcolorbox.sty"
    let available: Bool   // listed in the compiler's package bundle, so Install can fetch it
}

/// Answers "is this installed?" from Tectonic's cache, without touching the network.
/// Installed files sit flat in bundles/data/<digest>/; <digest>.index lists every file
/// the bundle offers.
final class PackageInventory {
    let cache: URL
    private var offered: Set<String>?
    private let offeredLock = NSLock()
    init(cache: URL) { self.cache = cache }
    private var dataFolder: URL { cache.appendingPathComponent("bundles/data") }

    func installedFiles() -> Set<String> {
        let fm = FileManager.default
        var names = Set<String>()
        for entry in (try? fm.contentsOfDirectory(at: dataFolder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            names.formUnion((try? fm.contentsOfDirectory(atPath: entry.path)) ?? [])
        }
        return names
    }
    /// Read once, from whichever thread asks first (builds run in the background).
    func offeredFiles() -> Set<String> {
        offeredLock.lock(); defer { offeredLock.unlock() }
        if let offered { return offered }
        var names = Set<String>()
        let fm = FileManager.default
        for index in (try? fm.contentsOfDirectory(at: dataFolder, includingPropertiesForKeys: nil)) ?? []
        where index.pathExtension == "index" {
            guard let text = try? String(contentsOf: index, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if let name = line.split(separator: " ", maxSplits: 1).first { names.insert(String(name)) }
            }
        }
        offered = names
        return names
    }

    /// Everything the project asks for (\documentclass, \usepackage, \RequirePackage, \LoadClass)
    /// plus any file a failed build reported as not found, minus what is installed or in the project.
    func missing(projectFiles: [URL], log: String) -> [MissingPackage] {
        let local = Set(projectFiles.map { $0.lastPathComponent })
        var wanted: [(String, String)] = []
        for file in projectFiles where ["tex", "sty", "cls"].contains(file.pathExtension.lowercased()) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            wanted += requestedFiles(in: text)
        }
        // A file the build could not find counts when the bundle offers it, or when it is a
        // package or class. Other misses (an image, an \input chapter) are the project's own.
        for file in notFoundFiles(in: log) where offeredFiles().contains(file) || ["sty", "cls"].contains((file as NSString).pathExtension) {
            wanted.append(((file as NSString).deletingPathExtension, file))
        }
        let installed = installedFiles()
        var seen = Set<String>(), result: [MissingPackage] = []
        for (name, file) in wanted where !seen.contains(file) && !installed.contains(file) && !local.contains(file) {
            seen.insert(file)
            result.append(MissingPackage(name: name, file: file, available: offeredFiles().contains(file)))
        }
        return result
    }
}

private let requestPattern = try! NSRegularExpression(
    pattern: #"\\(usepackage|RequirePackage|documentclass|LoadClass)\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}"#)
private let notFoundPattern = try! NSRegularExpression(pattern: #"File `([^']+)' not found"#)

/// (name, file) pairs requested by one source file. Comments are ignored, and names built
/// from macros are skipped because their real value is only known while compiling.
func requestedFiles(in source: String) -> [(String, String)] {
    let text = source.components(separatedBy: .newlines).map(stripComment).joined(separator: "\n")
    let ns = text as NSString
    var result: [(String, String)] = []
    for m in requestPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let command = ns.substring(with: m.range(at: 1))
        let ext = command == "documentclass" || command == "LoadClass" ? "cls" : "sty"
        for raw in ns.substring(with: m.range(at: 2)).split(separator: ",") {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains("\\"), !name.contains("#"), !name.contains("/") else { continue }
            result.append((name, name + "." + ext))
        }
    }
    return result
}
func notFoundFiles(in log: String) -> [String] {
    let ns = log as NSString
    return notFoundPattern.matches(in: log, range: NSRange(location: 0, length: ns.length))
        .map { ns.substring(with: $0.range(at: 1)) }
}
private func stripComment(_ line: String) -> String {
    var escaped = false
    for (i, c) in line.enumerated() {
        if c == "%" && !escaped { return String(line.prefix(i)) }
        escaped = c == "\\" && !escaped
    }
    return line
}
