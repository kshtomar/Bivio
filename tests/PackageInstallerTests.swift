import AppKit
import PDFKit

/// Covers Sources/PackageInstaller.swift: installing packages the compiler's bundle doesn't have
/// from CTAN, with the dependencies they need; taking out a package that can't load; uninstalling
/// without breaking packages that share files; and reading why a package didn't load. Uses the
/// network (CTAN), in a scratch cache and package folder.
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
        ["n": name, "c": "", "d": "", "t": [], "f": ["\(name).sty"], "dep": dep] as [String: Any]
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
