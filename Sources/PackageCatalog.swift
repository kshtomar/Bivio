import Foundation

/// One TeX Live package from the bundled catalog (built by scripts/make_catalog.py).
/// A TeX Live package can hold several LaTeX packages: "tools" holds longtable, array, ...
struct CatalogPackage: Decodable {
    let n: String          // TeX Live name
    let c: String          // one-line summary
    let d: String          // longer description
    let t: [String]        // CTAN topics
    let f: [String]        // .sty/.cls files it installs
    let dep: [String]      // TeX Live packages it depends on
    let l: String?         // license
    let v: String?         // version
    let ctan: String?      // path on CTAN
    let dtx: [String]?     // documented sources

    var name: String { n }
    var styles: [String] { f.filter { $0.hasSuffix(".sty") }.map { String($0.dropLast(4)) } }
    var classes: [String] { f.filter { $0.hasSuffix(".cls") }.map { String($0.dropLast(4)) } }
    /// The \usepackage name to offer first: its own name if it has one, else the first it holds.
    var mainStyle: String? { styles.contains(n) ? n : styles.first }
    var visibleTopics: [String] { t.filter { !$0.hasPrefix("tagged-pdf") } }
}

struct CatalogMatch {
    let package: CatalogPackage
    /// The LaTeX package or class inside it that the search matched, e.g. "longtable" in "tools".
    let file: String?
}

enum PackageStatus { case installed, notInstalled, notInCompiler }

final class PackageCatalog {
    let packages: [CatalogPackage]
    private let haystacks: [String]
    private let names: [String]
    private let stems: [[String]]
    fileprivate let ownerIndex: [String: String]

    init(url: URL) throws {
        struct File: Decodable { let packages: [CatalogPackage] }
        packages = try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).packages
        names = packages.map { $0.n.lowercased() }
        stems = packages.map { $0.f.map { String($0.dropLast(4)).lowercased() } }
        haystacks = packages.map { ([$0.n, $0.c, $0.d] + $0.t + $0.f).joined(separator: " ").lowercased() }
        var owners: [String: String] = [:]
        for p in packages { for f in p.f where owners[f] == nil { owners[f] = p.n } }
        ownerIndex = owners
    }

    /// Topics people can filter by, most common first.
    func commonTopics(limit: Int = 40) -> [String] {
        var counts: [String: Int] = [:]
        for p in packages { for topic in p.visibleTopics { counts[topic, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map { $0.key }
    }

    /// Every word must appear somewhere. Exact names rank first, then name prefixes, names
    /// containing the query, summaries, and finally descriptions and topics.
    func search(_ query: String, topic: String? = nil) -> [CatalogMatch] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let phrase = words.joined(separator: " ")
        var ranked: [(Int, Int, CatalogMatch)] = []
        for (i, p) in packages.enumerated() {
            if let topic, !p.t.contains(topic) { continue }
            if words.isEmpty { ranked.append((0, i, CatalogMatch(package: p, file: nil))); continue }
            guard words.allSatisfy({ haystacks[i].contains($0) }) else { continue }
            let file = stems[i].first(where: { $0 == phrase }) ?? stems[i].first(where: { $0.hasPrefix(phrase) })
            let rank: Int
            if names[i] == phrase { rank = 0 }
            else if file == phrase { rank = 1 }
            else if names[i].hasPrefix(phrase) { rank = 2 }
            else if file != nil { rank = 3 }
            else if names[i].contains(phrase) { rank = 4 }
            else if p.c.lowercased().contains(phrase) { rank = 5 }
            else { rank = 6 }
            let shown = file.flatMap { f in p.f.first { String($0.dropLast(4)).lowercased() == f } }.map { String($0.dropLast(4)) }
            ranked.append((rank, i, CatalogMatch(package: p, file: shown == p.n ? nil : shown)))
        }
        return ranked.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map { $0.2 }
    }
}

extension PackageInventory {
    /// Status of one LaTeX package or class file, e.g. "longtable.sty".
    func status(of file: String, installed: Set<String>) -> PackageStatus {
        if installed.contains(file) { return .installed }
        return offeredFiles().contains(file) ? .notInstalled : .notInCompiler
    }
    /// Downloads one package or class by compiling a two-line document that loads it, with
    /// downloads allowed, then reports whether the file is now installed. Called only from
    /// the Install button.
    func install(file: String, compiler: Compiler, scratch: URL) -> (installed: Bool, log: String) {
        let stem = (file as NSString).deletingPathExtension
        let isClass = file.hasSuffix(".cls")
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = isClass
                ? "\\documentclass{\(stem)}\n\\begin{document}\nx\n\\end{document}\n"
                : "\\documentclass{article}\n\\usepackage{\(stem)}\n\\begin{document}\nx\n\\end{document}\n"
            let main = folder.appendingPathComponent("install.tex")
            try source.write(to: main, atomically: true, encoding: .utf8)
            let result = compiler.build(main: main, output: folder.appendingPathComponent("out"), allowDownloads: true)
            // Some packages need options or another engine and stop the test document,
            // but their files are fetched before that; what counts is the cache.
            return (installedFiles().contains(file), result.log)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}

/// Remembers which packages were installed with an Install button, so only those offer
/// Uninstall; packages that ship with Workbench (the core LaTeX set) stay protected.
/// Stored as JSON in Application Support: TeX Live package name → its installed .sty/.cls files.
final class InstallLedger {
    let url: URL
    private(set) var packages: [String: [String]]
    init(url: URL) {
        self.url = url
        packages = (try? JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))) ?? [:]
    }
    func contains(_ name: String) -> Bool { packages[name] != nil }
    /// Credits newly installed .sty/.cls files to the catalog packages that own them, including
    /// dependencies that came along. Returns the package names recorded.
    @discardableResult func record(newFiles: Set<String>, catalog: PackageCatalog) -> [String] {
        var touched = Set<String>()
        for file in newFiles.sorted() {
            guard let owner = catalog.owner(of: file) else { continue }
            var files = packages[owner] ?? []
            if !files.contains(file) { files.append(file) }
            packages[owner] = files; touched.insert(owner)
        }
        if !touched.isEmpty { save() }
        return touched.sorted()
    }
    func remove(_ name: String) { packages[name] = nil; save() }
    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(packages).write(to: url, options: .atomic)
    }
}

extension PackageCatalog {
    /// The TeX Live package that installs a .sty/.cls file.
    func owner(of file: String) -> String? { ownerIndex[file] }
}

extension PackageInventory {
    /// Deletes these files from the compiler cache (an uninstall). Names with a path are refused.
    @discardableResult func remove(files: [String]) -> Int {
        let fm = FileManager.default
        var removed = 0
        let folders = ((try? fm.contentsOfDirectory(at: cache.appendingPathComponent("bundles/data"), includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for folder in folders {
            for file in files where !file.contains("/") && !file.hasPrefix(".") {
                let path = folder.appendingPathComponent(file)
                if fm.fileExists(atPath: path.path), (try? fm.removeItem(at: path)) != nil { removed += 1 }
            }
        }
        return removed
    }
}
