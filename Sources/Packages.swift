import Foundation

/// A package, class, font or other TeX file a document needs that the compiler cache does not hold.
struct MissingPackage: Equatable {
    let name: String      // what the user wrote, e.g. "tcolorbox"; a font's name, e.g. "msbm7"
    let file: String      // what TeX looks for, e.g. "tcolorbox.sty" or "msbm7.pfb"
    let available: Bool   // Install can get it: from the compiler's package bundle or from CTAN
    enum Kind { case package, font, file }
    var kind: Kind {
        let ext = (file as NSString).pathExtension.lowercased()
        return ["sty", "cls"].contains(ext) ? .package : fontExtensions.contains(ext) ? .font : .file
    }
}
/// Font files: metrics, glyphs (Type 1, OpenType, TrueType), virtual fonts, encodings.
let fontExtensions: Set<String> = ["tfm", "pfb", "pfa", "otf", "ttf", "ttc", "vf", "enc"]

/// Answers "is this installed?" from Tectonic's cache and Bivio's package folder, without
/// touching the network. Installed files sit flat in bundles/data/<digest>/; <digest>.index lists
/// every file the bundle offers. Packages from CTAN sit flat in the package folder.
final class PackageInventory {
    let cache: URL
    /// Packages downloaded from CTAN (the ones the bundle doesn't have).
    let packageFolder: URL?
    private var offered: Set<String>?
    private let offeredLock = NSLock()
    init(cache: URL, packageFolder: URL? = nil) { self.cache = cache; self.packageFolder = packageFolder }
    private var dataFolder: URL { cache.appendingPathComponent("bundles/data") }

    /// Files in the package folder (from CTAN).
    func storedFiles() -> Set<String> {
        guard let packageFolder else { return [] }
        return Set(((try? FileManager.default.contentsOfDirectory(atPath: packageFolder.path)) ?? []).filter { !$0.hasPrefix(".") })
    }
    func installedFiles() -> Set<String> {
        let fm = FileManager.default
        var names = storedFiles()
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
    /// With fromLogOnly (TeX Live engines, whose own packages this inventory can't see) only the
    /// files the build reported count. onCTAN says whether a file can be installed from CTAN.
    func missing(projectFiles: [URL], log: String, fromLogOnly: Bool = false, onCTAN: (String) -> Bool = { _ in false }) -> [MissingPackage] {
        let local = Set(projectFiles.map { $0.lastPathComponent })
        var wanted: [(String, String)] = []
        for file in projectFiles where !fromLogOnly && ["tex", "sty", "cls"].contains(file.pathExtension.lowercased()) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            wanted += requestedFiles(in: text)
        }
        // A file the build could not find counts when the bundle offers it, or when it is a
        // package or class. Other misses (an image, an \input chapter) are the project's own.
        for file in notFoundFiles(in: log) where offeredFiles().contains(file) || onCTAN(file) || ["sty", "cls"].contains((file as NSString).pathExtension) {
            let ext = (file as NSString).pathExtension
            wanted.append((["sty", "cls"].contains(ext) ? (file as NSString).deletingPathExtension : file, file))
        }
        // A font the built-in engine couldn't load or write, when the bundle has it. (TeX Live
        // engines take fonts from TeX Live, which Install doesn't add to.)
        if !fromLogOnly {
            for candidates in missingFontFiles(in: log) {
                if let file = candidates.first(where: { offeredFiles().contains($0) }) {
                    let ext = (file as NSString).pathExtension
                    wanted.append((ext == "enc" ? file : (file as NSString).deletingPathExtension, file))
                }
            }
        }
        // Under TeX Live a file the build reported missing is missing even if Bivio has a copy.
        let installed = fromLogOnly ? [] : installedFiles()
        var seen = Set<String>(), result: [MissingPackage] = []
        for (name, file) in wanted where !seen.contains(file) && !installed.contains(file) && !local.contains(file) {
            seen.insert(file)
            result.append(MissingPackage(name: name, file: file, available: offeredFiles().contains(file) || onCTAN(file)))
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

// XeTeX: "! Font TU/lmr/m/it/9=[lmroman9-italic]:mapping=tex-text; at 9.0pt not loadable: ...",
// "Font OT1/cmr/m/n/9=cmr9 at 9.0pt not loadable", "Font \x="Some Family/I" not loadable".
private let unloadableFontPattern = try! NSRegularExpression(
    pattern: #"Font [^=\n]*=(.+?)(?: at [0-9.]+pt| scaled [0-9]+)? not loadable"#)
// xdvipdfmx (and Tectonic's PK fallback) naming the glyph or encoding file it couldn't open:
// "This font is mapped to a physical font "msbm7.pfb"", "Please check if kpathsea library can
// find this font: msbm7.pfb", "Could not read encoding file: cm-super-t1.enc".
private let fontFileReportPattern = try! NSRegularExpression(
    pattern: #"(?:could not|couldn't|unable to|cannot|can find this font|mapped to a physical font|was assumed|not found)"#,
    options: .caseInsensitive)
private let fontFileNamePattern = try! NSRegularExpression(
    pattern: #"[A-Za-z0-9][A-Za-z0-9_+-]*(?:\.[A-Za-z0-9_+-]+)*\.(?:tfm|pfb|pfa|otf|ttf|ttc|vf|enc)\b"#, options: .caseInsensitive)

/// Fonts a failed build reported it couldn't load (XeTeX) or write into the PDF (xdvipdfmx).
/// Each entry lists the file names that font could be, best first: XeTeX names an OpenType font
/// without its extension ("[lmroman9-italic]") and a TeX font by its metric file ("cmr9"). Names
/// with a folder, and system fonts named by family, are the project's or the Mac's own.
func missingFontFiles(in log: String) -> [[String]] {
    let text = unwrapTeXLines(log)
    let ns = text as NSString
    var result: [[String]] = []
    for m in unloadableFontPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        var name = ns.substring(with: m.range(at: 1))
        let bracketed = name.hasPrefix("[")
        if bracketed { name = String(name.dropFirst().prefix { $0 != "]" }) }
        else if name.hasPrefix("\"") { continue }
        else { name = String(name.prefix { $0 != ":" && $0 != " " }) }
        guard !name.isEmpty, !name.contains("/") else { continue }
        if fontExtensions.contains((name as NSString).pathExtension.lowercased()) { result.append([name]) }
        else if bracketed { result.append([name + ".otf", name + ".ttf", name + ".pfb"]) }
        else { result.append([name + ".tfm", name + ".otf", name + ".ttf"]) }
    }
    for line in text.components(separatedBy: "\n") where !line.contains("not loadable") {
        let lineNS = line as NSString, whole = NSRange(location: 0, length: lineNS.length)
        guard fontFileReportPattern.firstMatch(in: line, range: whole) != nil else { continue }
        for m in fontFileNamePattern.matches(in: line, range: whole) { result.append([lineNS.substring(with: m.range)]) }
    }
    return result
}

/// TeX breaks its transcript lines at 79 characters, even inside a name ("Metric (TFM) file or
/// inst" / "alled font"). Joins such lines back for matching.
func unwrapTeXLines(_ log: String) -> String {
    var out = "", pending = ""
    for line in log.components(separatedBy: "\n") {
        if line.count == 79 { pending += line; continue }
        out += pending + line + "\n"; pending = ""
    }
    return out + pending
}
private func stripComment(_ line: String) -> String {
    var escaped = false
    for (i, c) in line.enumerated() {
        if c == "%" && !escaped { return String(line.prefix(i)) }
        escaped = c == "\\" && !escaped
    }
    return line
}
