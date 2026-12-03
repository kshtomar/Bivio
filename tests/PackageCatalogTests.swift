import AppKit
import PDFKit

/// Covers Sources/PackageCatalog.swift and the bundled catalog: search, installing one package from the bundle,
/// the install list (ledger) and Uninstall. Uses the network for siunitx, in a scratch cache.
func runPackageCatalogTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let root=t.folder
    let cache=try scratchCache(in:root)
    let engine=bundledCompiler(cache:cache)
    let inventory=PackageInventory(cache:cache)
    let catalog=try PackageCatalog(url:Bundle.main.resourceURL!.appendingPathComponent("PackageCatalog.json"))
    try require(catalog.packages.count>3000,"Catalog too small: \(catalog.packages.count)")
    let longtable=catalog.search("longtable").first
    try require(longtable?.package.n == "tools" && longtable?.file == "longtable","longtable should be found inside tools, got \(String(describing:longtable))")
    try require(catalog.search("tcolorbox").first?.package.n == "tcolorbox","Exact name should rank first")
    try require(catalog.search("coloured boxes").contains{$0.package.n == "tcolorbox"},"Search by description failed")
    try require(catalog.search("",topic:"maths").allSatisfy{$0.package.t.contains("maths")},"Topic filter leaked other topics")
    try require(catalog.search("zzqx no such package").isEmpty,"Nonsense query returned results")
    try require(catalog.owner(of:"ocherokee.sty") == "ocherokee" && catalog.owner(of:"afoot.sty") == "arabtex","A file shipped by several packages should come from the one named after it, else the first")
    let pinned=catalog.packages.filter{($0.h?.count ?? 0) == 128 && ($0.z ?? 0) > 0}.count
    try require(pinned == catalog.packages.count,"Every catalog package needs a SHA-512 checksum and size (\(pinned) of \(catalog.packages.count))")
    try require(inventory.status(of:"siunitx.sty",installed:inventory.installedFiles()) == .notInstalled,"siunitx should start not installed")
    let installer=PackageInstaller(catalog:catalog,inventory:inventory,compiler:Compiler(binary:engine.binary,cache:cache),scratch:root.appendingPathComponent("installs"))
    let single=installer.install(file:"siunitx.sty")
    try require(single.ok && single.added.isEmpty && inventory.status(of:"siunitx.sty",installed:inventory.installedFiles()) == .installed,"Installing one package failed: \(single.message)")
    try require(!inventory.installedFiles().contains("enumitem.sty"),"Installing siunitx installed enumitem too")
    try require(!fm.fileExists(atPath:root.appendingPathComponent("installs").path) || (try fm.contentsOfDirectory(atPath:root.appendingPathComponent("installs").path)).isEmpty,"Install left its test document behind")
    t.pass("catalog search (bundles, descriptions, topics) and single-package Install")
    // Install ledger and Uninstall: only packages installed with Install can be removed, and a removed
    // package is missing again for the next build.
    let ledger=InstallLedger(url:root.appendingPathComponent("Installed Packages.json"))
    ledger.record(newFiles:["siunitx.sty","not-a-package-file.sty"],catalog:catalog)
    try require(ledger.contains("siunitx") && InstallLedger(url:ledger.url).packages["siunitx"] == ["siunitx.sty"],"Ledger did not record siunitx or did not persist")
    try require(!ledger.contains("amsmath"),"A package shipped with Workbench was marked removable")
    let removed=inventory.remove(files:ledger.packages["siunitx"]!);ledger.remove("siunitx")
    try require(removed == 1 && inventory.status(of:"siunitx.sty",installed:inventory.installedFiles()) == .notInstalled && !InstallLedger(url:ledger.url).contains("siunitx"),"Uninstall did not remove siunitx")
    try require(inventory.remove(files:["../escape.sty","/etc/passwd"]) == 0,"Uninstall accepted a path")
    let usesSiunitx=root.appendingPathComponent("siunitx-doc.tex")
    try "\\documentclass{article}\n\\usepackage{siunitx}\n\\begin{document}\n\\SI{3}{\\metre}\n\\end{document}\n".write(to:usesSiunitx,atomically:true,encoding:.utf8)
    let afterUninstall=engine.build(main:usesSiunitx,output:root.appendingPathComponent("after-uninstall"))
    try require(!afterUninstall.success && inventory.missing(projectFiles:[usesSiunitx],log:afterUninstall.log).contains{$0.file == "siunitx.sty"},"After Uninstall the build should ask for siunitx again")
    t.pass("Uninstall removes only packages installed with Install, and builds ask for them again")
}
