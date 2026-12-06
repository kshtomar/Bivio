import AppKit
import PDFKit

/// Supplemental development cases exercise normal text/math/table composition independently of
/// the graph corpus. They do not replace its development or held-out vector cases.
func runPDFImportTextTests(_ t: TestReport) throws {
    let fm = FileManager.default, compiler = bundledCompiler()
    var evidence: [[String: Any]] = []
    for seed in 31...36 {
        let dir = t.folder.appendingPathComponent("seed-\(seed)")
        let original = dir.appendingPathComponent("original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let main = original.appendingPathComponent("main.tex")
        try importCorpusSource(seed: seed, vectorFigures: false).write(to: main, atomically: true, encoding: .utf8)
        try writeImportAsset(original.appendingPathComponent("asset.png"))
        let built = compiler.build(main: main, output: dir.appendingPathComponent("original-build"))
        guard built.success, let input = built.pdf else { t.fail("seed \(seed) original: \(built.log.suffix(1200))"); continue }
        let imported: PDFImport.Result
        do { imported = try PDFImport.run(input: input, destination: dir.appendingPathComponent("reconstructed")) }
        catch { t.fail("seed \(seed) import: \(error)"); continue }
        let recovered = imported.project.appendingPathComponent("main.tex")
        let tex = try String(contentsOf: recovered, encoding: .utf8)
        let rebuilt = compiler.build(main: recovered, output: dir.appendingPathComponent("reconstructed-build"))
        guard rebuilt.success, let output = rebuilt.pdf else { t.fail("seed \(seed) reconstructed compile: \(rebuilt.log.suffix(1800))"); continue }
        let comparison = try compareImportedPDFs(input, output, tex: recovered, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        evidence.append(["seed": seed, "partition": "supplemental development", "comparison": comparison])
        t.check(metrics["wordSimilarity", default: 0] >= 0.95, "seed \(seed) ordered layout words >=95%")
        t.check(metrics["pageCountMatch"] == 1 && metrics["pageSizeMatch"] == 1, "seed \(seed) page count and media size")
        for (name, minimum) in pdfImportQualityMinima {
            t.check(metrics[name].map { $0 >= minimum } == true, "seed \(seed) \(name) >= \(minimum)")
        }
        let compact = tex.filter { !$0.isWhitespace }
        t.check(compact.range(of: #"\\sum(?:\\limits)?_\{k=1\}\^\{?n\}?"#, options: .regularExpression) != nil
                && compact.contains("\\frac{n(n+1)}{2}"), "seed \(seed) sum limits and fraction denominator remain in one editable formula")
        t.check(metrics["imageCountMatch"] == 1, "seed \(seed) embedded image count")
        t.check(tex.contains("\\section") && tex.contains("\\begin{itemize}") && tex.contains("\\begin{tabular}") && tex.contains("\\includegraphics"), "seed \(seed) editable headings, lists, tables and images")
        t.check(metrics["noPageSnapshots"] == 1 && metrics["noAbsolutePositioning"] == 1, "seed \(seed) no page snapshots or positioned glyph mosaics")
        t.note("seed \(seed): words=\(metrics["wordSimilarity", default: 0]), rawWords=\(metrics["rawWordSimilarity", default: 0]), pageWords=\(metrics["pageWordSimilarity", default: 0]), inkF1=\(metrics["visualInkF1", default: 0]), SSIM=\(metrics["visualSSIM", default: 0])")
        if seed == 31 {
            let screenshots = t.folder.appendingPathComponent("screenshots")
            try fm.createDirectory(at: screenshots, withIntermediateDirectories: true)
            for image in try fm.contentsOfDirectory(at: dir.appendingPathComponent("pages"), includingPropertiesForKeys: nil) {
                try fm.copyItem(at: image, to: screenshots.appendingPathComponent("seed-\(seed)-" + image.lastPathComponent))
            }
            let edited = tex.replacingOccurrences(of: "First observation", with: "Edited observation")
            try require(edited != tex, "An editable paragraph was not recovered")
            try edited.write(to: recovered, atomically: true, encoding: .utf8)
            let edit = compiler.build(main: recovered, output: dir.appendingPathComponent("edited-build"))
            t.check(edit.success && edit.pdf.flatMap { PDFDocument(url: $0)?.string }?.contains("Edited observation") == true, "editing recovered prose changes the output PDF")
        }
    }
    try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
}
