import AppKit
import PDFKit

/// Reproducible combinations, compiled with the actual bundled compiler inside its sandbox.
/// Seeds 1–12 are development cases; 1001–1008 are held out from implementation tuning.
func importCorpusSource(seed: Int, vectorFigures: Bool = true) -> String {
    var state = UInt64(seed) &* 6364136223846793005 &+ 1
    func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 32) % UInt64(n)) }
    let sizes = ["10pt", "11pt", "12pt"], papers = ["letterpaper", "a4paper"]
    let size = sizes[next(3)], paper = papers[next(2)], margin = ["1in", "25mm", "30mm"][next(3)]
    let words = ["model", "signal", "structure", "surface", "sample", "method", "analysis", "stable", "linear", "local", "result", "system"]
    let packages = "amsmath,amssymb,graphicx,booktabs" + (vectorFigures ? ",tikz" : "")
    var s = "\\documentclass[\(size),\(paper)]{article}\n\\usepackage[margin=\(margin)]{geometry}\n\\usepackage{\(packages)}\n"
    // Info metadata is optional: half the corpus has it, half must infer its packages.
    if seed % 2 == 0 { s += "\\special{pdf:docinfo << /BivioPackages (\(packages)) >>}\n" }
    s += "\\begin{document}\n"
    for section in 1...2 {
        s += "\\section{\(words[next(words.count)].capitalized) \(section)}\n"
        for _ in 0..<(2 + next(3)) {
            for _ in 0..<(2 + next(3)) {
                s += "The \(words[next(words.count)]) compares the \(words[next(words.count)]) with a \\textbf{stable} \\emph{result}. "
            }
            s += "\n\n"
        }
        s += "\\begin{itemize}\\item First observation.\\item Second observation.\\end{itemize}\n"
        s += "An inline expression $x_{\(next(7))}^{2}+\\alpha=\\frac{1}{n}$ is editable.\n"
        s += "\\[\\sum_{k=1}^{n} k = \\frac{n(n+1)}{2}\\]\n"
        s += "\\begin{center}\\begin{tabular}{lrr}\\toprule Name & Count & Value\\\\\\midrule Alpha & \(next(90)+10) & 2.5\\\\ Beta & \(next(90)+10) & 3.5\\\\\\bottomrule\\end{tabular}\\end{center}\n"
        if section == 1 {
            s += "\\begin{figure}[h]\\centering\\includegraphics[width=0.25\\linewidth]{asset.png}\\caption{Embedded image.}\\end{figure}\n"
        } else if vectorFigures {
            let offset = 2 + next(3)
            s += "\\begin{figure}[h]\\centering\\begin{tikzpicture}\\node[draw,circle] (a) at (0,0) {A};\\node[draw,rectangle] (b) at (\(offset),0) {B};\\draw[->,blue,thick] (a)--(b);\\draw[red] (0,-1) .. controls (1,-2) and (2,0) .. (\(offset),-1);\\end{tikzpicture}\\caption{Vector graph.}\\end{figure}\n"
        }
    }
    return s + "\\end{document}\n"
}

func writeImportAsset(_ url: URL) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for y in 0..<64 { for x in 0..<96 {
        image.setColor(NSColor(calibratedRed: CGFloat(x)/96, green: CGFloat(y)/64, blue: x < 48 ? 0.2 : 0.8, alpha: 1), atX: x, y: y)
    } }
    try image.representation(using: .png, properties: [:])!.write(to: url)
}

func compareImportedPDFs(_ a: URL, _ b: URL, tex: URL, folder: URL) throws -> [String: Any] {
    let helper = Bundle.main.resourceURL!.appendingPathComponent("Reconstruct/pdf2tex")
    let log = folder.appendingPathComponent("comparison.json")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let handle = try FileHandle(forWritingTo: log); defer { try? handle.close() }
    var sandbox = Sandbox(); sandbox.readable = [a, b, tex, helper.deletingLastPathComponent()]
    sandbox.writable = [folder]; sandbox.temporary = folder; sandbox.executables = [helper]; sandbox.cpuSeconds = 60
    let (exe, args) = sandbox.wrap(helper, ["compare", a.path, b.path, "--tex", tex.path, "--json", "--png", folder.appendingPathComponent("pages").path])
    let p = Process(); p.executableURL = exe; p.arguments = args
    p.standardOutput = handle; p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    try require(p.terminationStatus == 0, "Comparison helper failed")
    return try JSONSerialization.jsonObject(with: Data(contentsOf: log)) as! [String: Any]
}

let pdfImportQualityMinima: [(String, Double)] = [
            ("rawWordSimilarity", 0.90), ("pageWordSimilarity", 0.75),
            ("sizeAgreement", 0.90), ("styleAgreement", 0.95), ("mathSimilarity", 0.85), ("mathAlignedInkF1", 0.95),
            ("sourceTextCoverage", 0.90), ("positionWithin2pt", 0.50),
            ("imagePixelSimilarity", 0.99), ("vectorPathCountRatio", 0.75), ("visualInkF1", 0.50)
        ]

/// The bundled compiler with TikZ installed the way the Install bar installs it, into a scratch
/// cache: the app's own cache doesn't ship TikZ, so an imported drawing asks for it once.
/// Uses the network (Tectonic's bundle).
func pdfImportCompiler(_ t: TestReport, extra: [String] = []) throws -> Compiler {
    let root = t.folder.appendingPathComponent("tikz-cache")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let cache = try scratchCache(in: root)
    let folder = root.appendingPathComponent("Packages")
    let compiler = Compiler(binary: bundledCompiler().binary, cache: cache, packageFolder: folder)
    let catalog = try PackageCatalog(url: Bundle.main.resourceURL!.appendingPathComponent("PackageCatalog.json"))
    let installer = PackageInstaller(catalog: catalog, inventory: PackageInventory(cache: cache, packageFolder: folder),
                                     compiler: compiler, scratch: root.appendingPathComponent("installs"))
    for file in ["tikz.sty"] + extra {
        let outcome = installer.install(file: file)
        try require(outcome.ok, "\(file) did not install into the test cache: \(outcome.message)")
    }
    t.pass("TikZ installs through Bivio's package installer, as the Install bar does")
    return compiler
}

func runPDFImportTests(_ t: TestReport) throws {
    let fm = FileManager.default, compiler = try pdfImportCompiler(t)
    var evidence: [[String: Any]] = []
    let seeds = ProcessInfo.processInfo.environment["BIVIO_PDF_IMPORT_DEVELOPMENT"] == "1" ? Array(1...12) : Array(1...12) + Array(1001...1008)
    for seed in seeds {
        let dir = t.folder.appendingPathComponent("seed-\(seed)")
        let original = dir.appendingPathComponent("original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try writeImportAsset(original.appendingPathComponent("asset.png"))
        let source = original.appendingPathComponent("main.tex")
        try importCorpusSource(seed: seed).write(to: source, atomically: true, encoding: .utf8)
        let first = compiler.build(main: source, output: dir.appendingPathComponent("original-build"))
        guard first.success, let a = first.pdf else { t.fail("seed \(seed) original compile: \(first.log.suffix(1600))"); continue }
        let result: PDFImport.Result
        do { result = try PDFImport.run(input: a, destination: dir.appendingPathComponent("reconstructed")) }
        catch { t.fail("seed \(seed) import: \(error)"); continue }
        let main = result.project.appendingPathComponent("main.tex")
        let text = try String(contentsOf: main, encoding: .utf8)
        let second = compiler.build(main: main, output: dir.appendingPathComponent("reconstructed-build"))
        guard second.success, let b = second.pdf else { t.fail("seed \(seed) reconstruction compile: \(second.log.suffix(1600))"); continue }
        let comparison = try compareImportedPDFs(a, b, tex: main, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        evidence.append(["seed": seed, "partition": seed < 1000 ? "development" : "held-out", "comparison": comparison])
        t.check(metrics["wordSimilarity", default: 0] >= 0.95, "seed \(seed) ordered words >=95%")
        t.check(metrics["pageCountMatch"] == 1 && metrics["pageSizeMatch"] == 1, "seed \(seed) page count and size")
        // Declare quality targets before inspecting held-out reconstructions. Missing measurements
        // fail rather than being silently skipped by the old standalone corpus runner.
        for (name, minimum) in pdfImportQualityMinima {
            t.check(metrics[name].map { $0 >= minimum } == true, "seed \(seed) \(name) >= \(minimum)")
        }
        t.check(metrics["imageCountMatch"] == 1, "seed \(seed) embedded image count")
        t.check(text.contains("\\includegraphics") && text.contains("\\begin{tikzpicture}"), "seed \(seed) editable image and TikZ source")
        // The drawing comes back as a graph: labelled nodes A and B, and an arrow between the nodes.
        let nodeA = text.range(of: #"\\node\[draw[^\]]*circle[^\]]*\] \((n[0-9]+)\) at \([^)]*\) \{A\}"#, options: .regularExpression) != nil
        let nodeB = text.range(of: #"\\node\[draw[^\]]*rectangle[^\]]*\] \((n[0-9]+)\) at \([^)]*\) \{B\}"#, options: .regularExpression) != nil
        let edge = text.range(of: #"\\draw\[[^\]]*->[^\]]*\] \(n[0-9]+[.0-9-]*\) -- \(n[0-9]+[.0-9-]*\)"#, options: .regularExpression) != nil
        t.check(nodeA && nodeB && edge, "seed \(seed) graph rebuilt as TikZ nodes A and B joined by an arrow")
        t.check(text.contains("\\section") && text.contains("\\begin{itemize}") && text.contains("\\begin{tabular}"), "seed \(seed) editable headings, lists and tables")
        t.check(metrics["noPageSnapshots"] == 1 && metrics["noAbsolutePositioning"] == 1, "seed \(seed) no page snapshots or positioned glyph mosaics")
        t.note("seed \(seed): words=\(metrics["wordSimilarity", default: 0]), pageWords=\(metrics["pageWordSimilarity", default: 0]), inkF1=\(metrics["visualInkF1", default: 0]), SSIM=\(metrics["visualSSIM", default: 0])")
        if seed == 1 || seed == 1001 {
            let screenshots = t.folder.appendingPathComponent("screenshots")
            try fm.createDirectory(at: screenshots, withIntermediateDirectories: true)
            for image in try fm.contentsOfDirectory(at: dir.appendingPathComponent("pages"), includingPropertiesForKeys: nil) {
                try fm.copyItem(at: image, to: screenshots.appendingPathComponent("seed-\(seed)-" + image.lastPathComponent))
            }
        }
        if seed == 1 {
            let edited = text.replacingOccurrences(of: "First observation", with: "Edited observation")
            try edited.write(to: main, atomically: true, encoding: .utf8)
            let edit = compiler.build(main: main, output: dir.appendingPathComponent("edited-build"))
            t.check(edit.success && edit.pdf.flatMap { PDFDocument(url: $0)?.string }?.contains("Edited observation") == true, "an edit in recovered prose appears in the compiled PDF")
            do { _ = try PDFImport.run(input: a, destination: result.project); t.fail("existing destination accepted") }
            catch { t.pass("existing destination rejected without overwrite") }
        }
    }
    try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
    let invalid = t.folder.appendingPathComponent("broken.pdf"); try Data("not PDF".utf8).write(to: invalid)
    do { _ = try PDFImport.run(input: invalid, destination: t.folder.appendingPathComponent("bad")); t.fail("malformed PDF accepted") }
    catch { t.pass("malformed PDF fails without creating a project") }
    t.check(!fm.fileExists(atPath: t.folder.appendingPathComponent("bad").path), "failed import leaves no output project")
}
