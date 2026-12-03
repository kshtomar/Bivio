import AppKit
import CryptoKit
import PDFKit

/// Covers Sources/PackageInstaller.swift: installing packages the compiler's bundle doesn't have
/// from CTAN, with the dependencies they need; taking out a package that can't load; uninstalling
/// without breaking packages that share files; reading why a package didn't load; and refusing
/// downloads that don't match the catalog's checksum or that try to escape their folder. Uses
/// the network (CTAN), in a scratch cache and package folder.
func runPackageInstallerTests(_ t: TestReport) throws {
    let fm = FileManager.default
    let root = t.folder
    let cache = try scratchCache(in: root)
    let folder = root.appendingPathComponent("Packages")
    let base = bundledCompiler(cache: cache)
    let compiler = Compiler(binary: base.binary, cache: cache, packageFolder: folder)
    let inventory = PackageInventory(cache: cache, packageFolder: folder)
    let catalog = try PackageCatalog(url: Bundle.main.resourceURL!.appendingPathComponent("PackageCatalog.json"))
    let installer = PackageInstaller(catalog: catalog, inventory: inventory, compiler: compiler, scratch: root.appendingPathComponent("installs"))
    var steps: [String] = []
    installer.progress = { steps.append($0) }
    let ledger = InstallLedger(url: root.appendingPathComponent("Installed Packages.json"))

    // A package the bundle lacks, with no dependencies.
    for name in ["fixdif", "codedescribe", "tikzfill"] {
        try require(installer.needsCTAN(catalog.package(named: name)!), "\(name) should be missing from the bundle (pick another test package)")
    }
    try require(inventory.status(of: "fixdif.sty", installed: inventory.installedFiles()) == .notInstalled, "fixdif should start not installed")
    let fixdif = installer.install(file: "fixdif.sty")
    try require(fixdif.ok && fixdif.added.map(\.name) == ["fixdif"] && fm.fileExists(atPath: folder.appendingPathComponent("fixdif.sty").path), "fixdif did not install from CTAN: \(fixdif.message)")
    try require(inventory.status(of: "fixdif.sty", installed: inventory.installedFiles()) == .installed && fixdif.message == "Installed fixdif.", "fixdif should show as installed: \(fixdif.message)")
    let doc = root.appendingPathComponent("uses-fixdif.tex")
    try "\\documentclass{article}\n\\usepackage{fixdif}\n\\begin{document}\n$\\d x$\n\\end{document}\n".write(to: doc, atomically: true, encoding: .utf8)
    let offline = compiler.build(main: doc, output: root.appendingPathComponent("uses-fixdif"))
    try require(offline.success, "A document using fixdif should build without downloads after Install: \(offline.log)")
    try require(!fm.fileExists(atPath: root.appendingPathComponent("installs").path) || (try fm.contentsOfDirectory(atPath: root.appendingPathComponent("installs").path)).isEmpty, "Install left downloads or test documents behind")
    t.pass("a package the bundle lacks installs from CTAN and builds offline afterwards")

    // Dependencies, with made-up packages in local archives and a matching catalog: wbtop lists
    // wbdeclared, and also loads wbhidden, which it doesn't list.
    let ctan = root.appendingPathComponent("ctan")
    let sources: [(String, String)] = [
        ("wbtop", "\\ProvidesPackage{wbtop}\n\\RequirePackage{wbdeclared}\n\\RequirePackage{wbhidden}\n\\newcommand\\wbtop{Top \\wbdeclared\\ \\wbhidden}\n"),
        ("wbdeclared", "\\ProvidesPackage{wbdeclared}\n\\newcommand\\wbdeclared{declared}\n"),
        ("wbhidden", "\\ProvidesPackage{wbhidden}\n\\newcommand\\wbhidden{hidden}\n"),
    ]
    for (name, body) in sources {
        let dir = ctan.appendingPathComponent("src/\(name)/tex/latex/\(name)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try body.write(to: dir.appendingPathComponent("\(name).sty"), atomically: true, encoding: .utf8)
        let tar = Process(); tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cJf", ctan.appendingPathComponent("\(name).tar.xz").path, "-C", ctan.appendingPathComponent("src/\(name)").path, "tex"]
        try tar.run(); tar.waitUntilExit()
    }
    let entries = [("wbtop", ["wbdeclared"]), ("wbdeclared", []), ("wbhidden", [])].map { name, dep in
        catalogEntry(name, files: ["\(name).sty"], dep: dep, archive: ctan.appendingPathComponent("\(name).tar.xz"))
    }
    let catalogFile = root.appendingPathComponent("test-catalog.json")
    try JSONSerialization.data(withJSONObject: ["packages": entries]).write(to: catalogFile)
    let local = PackageInstaller(catalog: try PackageCatalog(url: catalogFile), inventory: inventory, compiler: compiler, scratch: root.appendingPathComponent("installs"))
    local.archiveURL = { ctan.appendingPathComponent("\($0).tar.xz") }
    steps = []
    local.progress = { steps.append($0) }
    let wbtop = local.install(file: "wbtop.sty")
    try require(wbtop.ok && wbtop.added.map(\.name) == ["wbtop", "wbdeclared", "wbhidden"], "wbtop should bring wbdeclared (listed) and wbhidden (found by loading): \(wbtop.message) \(wbtop.added.map(\.name))")
    try require(wbtop.message == "Installed wbtop, plus 2 packages it needs: wbdeclared, wbhidden." && steps.contains("Downloading wbhidden, needed by wbtop…"), "The install should name what came along: \(wbtop.message) / \(steps)")
    for package in wbtop.added { ledger.record(package: package.name, files: package.files) }
    t.pass("listed dependencies install first, unlisted ones are found by loading the package, and both are named")

    // A real one whose unlisted dependency needs a newer LaTeX: both are taken out again.
    let beforeCodedescribe = inventory.storedFiles()
    let codedescribe = installer.install(file: "codedescribe.sty")
    try require(!codedescribe.ok && inventory.storedFiles() == beforeCodedescribe && !fm.fileExists(atPath: folder.appendingPathComponent("pkginfograb.sty").path), "A failed install should also take out the dependencies it brought: \(codedescribe.message)")
    t.pass("a failed install also takes out the dependencies it downloaded")

    // A package written for a newer LaTeX than the bundle's: taken out again, with the reason.
    let before = inventory.storedFiles()
    let tikzfill = installer.install(file: "tikzfill.sty")
    try require(!tikzfill.ok && tikzfill.message.contains("newer LaTeX") && tikzfill.message.contains("TeX Live"), "tikzfill should fail with the newer-LaTeX reason: \(tikzfill.message)")
    try require(inventory.storedFiles() == before && inventory.status(of: "tikzfill.sty", installed: inventory.installedFiles()) == .notInstalled, "A failed install left files behind")
    t.pass("a package that can't load is taken out again and the reason is given")

    // Uninstall: files another installed package lists stay.
    ledger.record(package: "sharer", files: ["wbhidden.sty"])
    try require(!ledger.filesOnlyIn("wbhidden").contains("wbhidden.sty") && ledger.filesOnlyIn("wbtop") == ["wbtop.sty"], "Shared files should be kept")
    inventory.remove(files: ledger.filesOnlyIn("wbtop")); ledger.remove("wbtop")
    inventory.remove(files: ledger.filesOnlyIn("wbhidden")); ledger.remove("wbhidden")
    try require(!fm.fileExists(atPath: folder.appendingPathComponent("wbtop.sty").path) && fm.fileExists(atPath: folder.appendingPathComponent("wbhidden.sty").path) && fm.fileExists(atPath: folder.appendingPathComponent("wbdeclared.sty").path), "Uninstalling wbtop should remove only wbtop, and keep shared wbhidden")
    try require(InstallLedger(url: ledger.url).contains("wbdeclared") && !InstallLedger(url: ledger.url).contains("wbtop"), "Ledger did not persist the uninstall")
    t.pass("uninstall removes a package's own files and keeps shared ones")

    try checkDownloadSafeguards(t, root: root, compiler: compiler, inventory: inventory, folder: folder)

    // Reading why a package didn't load.
    try require(diagnose("! Package luacode Error: LuaTeX is required for this package.", ctanFiles: []) == .needsEngine(.lualatex), "LuaTeX requirement not recognised")
    try require(diagnose("! LaTeX Error: This package requires pdfTeX.", ctanFiles: []) == .needsEngine(.pdflatex), "pdfTeX requirement not recognised")
    try require(diagnose("! LaTeX Error: File `nothere.sty' not found.", ctanFiles: []) == .missingFile("nothere.sty"), "Missing file not recognised")
    try require(diagnose("error: new.code.tex:12: Undefined control sequence", ctanFiles: ["new.code.tex"]) == .needsNewerLaTeX, "Newer-LaTeX failure not recognised")
    if case .other(let text) = diagnose("error: doc.tex:3: Something else went wrong", ctanFiles: []) {
        try require(text.contains("Something else went wrong"), "First error not reported")
    } else { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Other errors should be reported as they are"]) }
    t.pass("load failures are read as: needs LuaTeX/pdfTeX, missing file, newer LaTeX, or the first error")
}

/// A test catalog record whose checksum and size match the archive (or are left out).
private func catalogEntry(_ name: String, files: [String], dep: [String] = [], archive: URL?) -> [String: Any] {
    var entry: [String: Any] = ["n": name, "c": "", "d": "", "t": [], "f": files, "dep": dep]
    if let archive, let data = try? Data(contentsOf: archive) {
        entry["h"] = SHA512.hash(data: data).map { String(format: "%02x", $0) }.joined()
        entry["z"] = data.count
    }
    return entry
}

/// Packs `files` (path inside the archive → contents) into <name>.tar.xz. extra adds tar options,
/// e.g. -P and -s to write a path that climbs out of the archive.
private func makeArchive(_ name: String, in ctan: URL, files: [String: String], links: [String: String] = [:],
                         executable: [String] = [], extra: [String] = []) throws -> URL {
    let fm = FileManager.default
    let src = ctan.appendingPathComponent("src/\(name)")
    for (path, body) in files {
        let url = src.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url, atomically: true, encoding: .utf8)
    }
    for (path, target) in links {
        let url = src.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    }
    for path in executable { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: src.appendingPathComponent(path).path) }
    let archive = ctan.appendingPathComponent("\(name).tar.xz")
    let tar = Process(); tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.currentDirectoryURL = src
    tar.arguments = ["-cJf", archive.path] + extra + ["tex"]
    try tar.run(); tar.waitUntilExit()
    try require(tar.terminationStatus == 0, "Could not build the test archive \(name)")
    return archive
}

/// Downloads from CTAN must match the catalog, stay inside their folder, and install only plain
/// TeX files; a refused download leaves the package folder as it was.
private func checkDownloadSafeguards(_ t: TestReport, root: URL, compiler: Compiler, inventory: PackageInventory, folder: URL) throws {
    let fm = FileManager.default
    let ctan = root.appendingPathComponent("ctan-safeguards")
    try fm.createDirectory(at: ctan, withIntermediateDirectories: true)
    let sty = { (name: String) in "\\ProvidesPackage{\(name)}\n\\newcommand\\\(name){ok}\n" }

    // wbswapped: the catalog's checksum is for the real archive; the mirror serves another.
    let genuine = try makeArchive("wbswapped", in: ctan, files: ["tex/latex/wbswapped/wbswapped.sty": sty("wbswapped")])
    let genuineEntry = catalogEntry("wbswapped", files: ["wbswapped.sty"], archive: genuine)
    try fm.removeItem(at: genuine); try fm.removeItem(at: ctan.appendingPathComponent("src/wbswapped"))
    _ = try makeArchive("wbswapped", in: ctan, files: ["tex/latex/wbswapped/wbswapped.sty": sty("wbswapped") + "\\immediate\\write18{touch pwned}\n"])
    // wbunsigned: the catalog has no checksum for it.
    let unsigned = try makeArchive("wbunsigned", in: ctan, files: ["tex/latex/wbunsigned/wbunsigned.sty": sty("wbunsigned")])
    // wbescape: an entry that climbs out of the archive's folder.
    let escape = try makeArchive("wbescape", in: ctan, files: ["tex/latex/wbescape/wbescape.sty": sty("wbescape")],
                                 extra: ["-P", "-s", ",^tex/latex/wbescape/,../../,"])
    // wblinks: a symbolic link to a file outside, an executable file and a hidden file, next to the real package.
    let secret = root.appendingPathComponent("secret.txt")
    try "do not copy".write(to: secret, atomically: true, encoding: .utf8)
    let links = try makeArchive("wblinks", in: ctan, files: [
        "tex/latex/wblinks/wblinks.sty": sty("wblinks"),
        "tex/latex/wblinks/wbtool.lua": "-- helper\n",
        "tex/latex/wblinks/.hidden.sty": "hidden",
    ], links: ["tex/latex/wblinks/wbsecret.sty": secret.path], executable: ["tex/latex/wblinks/wbtool.lua"])

    // wbbinary: a Mach-O program hidden among the TeX files.
    let binaryArchive = try makeArchive("wbbinary", in: ctan, files: ["tex/latex/wbbinary/wbbinary.sty": sty("wbbinary")])
    let binarySource = ctan.appendingPathComponent("src/wbbinary/tex/latex/wbbinary/helper.sty")
    try Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01]).write(to: binarySource)
    try fm.removeItem(at: binaryArchive)
    let repack = Process(); repack.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); repack.currentDirectoryURL = ctan.appendingPathComponent("src/wbbinary")
    repack.arguments = ["-cJf", binaryArchive.path, "tex"]; try repack.run(); repack.waitUntilExit()

    let catalogFile = root.appendingPathComponent("safeguard-catalog.json")
    try JSONSerialization.data(withJSONObject: ["packages": [
        genuineEntry,
        catalogEntry("wbunsigned", files: ["wbunsigned.sty"], archive: nil),
        catalogEntry("wbescape", files: ["wbescape.sty"], archive: escape),
        catalogEntry("wblinks", files: ["wblinks.sty"], archive: links),
        catalogEntry("wbweb", files: ["wbweb.sty"], archive: unsigned),
        catalogEntry("wbbinary", files: ["wbbinary.sty"], archive: binaryArchive),
    ]]).write(to: catalogFile)
    let installer = PackageInstaller(catalog: try PackageCatalog(url: catalogFile), inventory: inventory, compiler: compiler, scratch: root.appendingPathComponent("installs"))
    installer.archiveURL = { ctan.appendingPathComponent("\($0).tar.xz") }
    var before = inventory.storedFiles()

    let swapped = installer.install(file: "wbswapped.sty")
    try require(!swapped.ok && swapped.message.contains("checksum") && inventory.storedFiles() == before, "A download that doesn't match the catalog's checksum should be refused: \(swapped.message)")
    let missing = installer.install(file: "wbunsigned.sty")
    try require(!missing.ok && missing.message.contains("no checksum") && inventory.storedFiles() == before, "A package without a checksum should be refused: \(missing.message)")
    t.pass("a download that doesn't match the catalog's SHA-512 and size, or has no checksum, is refused and installs nothing")

    let escaped = installer.install(file: "wbescape.sty")
    try require(!escaped.ok && escaped.message.contains("outside") && inventory.storedFiles() == before, "An archive with a ../ entry should be refused: \(escaped.message)")
    try require(!fm.fileExists(atPath: root.appendingPathComponent("installs/wbescape.sty").path) && !fm.fileExists(atPath: root.appendingPathComponent("wbescape.sty").path), "The ../ entry was unpacked")
    t.pass("an archive with an entry outside its own folder is refused before it is unpacked")

    let program = installer.install(file: "wbbinary.sty")
    try require(!program.ok && program.message.contains("compiled program") && inventory.storedFiles() == before, "An archive with a compiled program among its TeX files should be refused: \(program.message)")
    t.pass("an archive hiding a compiled program among its TeX files is refused")

    let linked = installer.install(file: "wblinks.sty")
    try require(linked.ok && Set(linked.added.flatMap(\.files)) == ["wblinks.sty", "wbtool.lua"], "wblinks should install only its regular files: \(linked.message) \(linked.added)")
    try require(!fm.fileExists(atPath: folder.appendingPathComponent("wbsecret.sty").path) && !fm.fileExists(atPath: folder.appendingPathComponent(".hidden.sty").path), "A symbolic link or hidden file was copied into the package folder")
    let mode = (try fm.attributesOfItem(atPath: folder.appendingPathComponent("wbtool.lua").path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
    try require(mode & 0o111 == 0 && mode & 0o022 == 0, "Installed files should be neither executable nor writable by others (mode \(String(mode, radix: 8)))")
    inventory.remove(files: linked.added.flatMap(\.files))
    t.pass("symbolic links and hidden files in an archive are skipped, and installed files are not executable")

    before = inventory.storedFiles()
    installer.archiveURL = { URL(string: "http://mirror.ctan.org/systems/texlive/tlnet/archive/\($0).tar.xz")! }
    let plain = installer.install(file: "wbweb.sty")
    try require(!plain.ok && plain.message.contains("HTTPS") && inventory.storedFiles() == before, "A download over plain HTTP should be refused: \(plain.message)")
    for bad in ["../evil.sty", "a b.sty", "x^^5cinput.sty", ".hidden.sty", "evil", "dir/x.sty", "x.sty\n.cls", "x.sty\n"] {
        let outcome = installer.install(file: bad)
        try require(!outcome.ok && outcome.message.contains("isn't the name"), "\(bad) should be refused as a name: \(outcome.message)")
    }
    for (entry, safe) in [("tex/latex/x/x.sty", true), ("tlpkg/tlpobj/x.tlpobj", true), ("../x.sty", false), ("tex/../../x", false), ("/etc/x", false), ("~/x", false), ("tex/x\u{1b}.sty", false)] {
        try require(InstallPolicy.isSafeEntry(entry) == safe, "isSafeEntry(\(entry)) should be \(safe)")
    }
    t.pass("plain-HTTP downloads, names that aren't plain package files, and unsafe archive paths are refused")
}
