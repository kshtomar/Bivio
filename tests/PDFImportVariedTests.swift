import Foundation
import PDFKit

/// The varied generated corpus (Reconstruct/Sources/Tests/Generator.swift, shared with the
/// standalone runner): document class sizes, letter and A4 paper, default and geometry margins,
/// Computer Modern, Times, Palatino and Latin Modern, numbered sections and subsections, prose with
/// bold, italic and typewriter words and inline math, displayed and aligned equations, nested
/// lists, booktabs and ruled tables, JPEG and PNG figures, TikZ graphs and footnotes, each
/// document naming its packages in its PDF Info dictionary. All compiled with the bundled compiler.
///
/// Development seeds 100–139 were used while tuning the reconstruction. Held-out seeds 7001–7030
/// were first run after the thresholds below were set and are not used for tuning; set
/// BIVIO_PDF_IMPORT_VARIED to "development" or "held-out" to run one partition. Uses the network
/// once, to install TikZ and the Times and Palatino packages into a scratch cache.
let variedQualityMinima: [(String, Double)] = [
    ("wordSimilarity", 0.95), ("pageWordSimilarity", 0.75), ("pageCountRatio", 0.75), ("styleAgreement", 0.95),
    ("sizeAgreement", 0.90), ("mathSimilarity", 0.85), ("visualInkF1", 0.50), ("sourceTextCoverage", 0.90),
    ("noPageSnapshots", 1), ("noAbsolutePositioning", 1),
]
/// Across each partition: the minima above let one hard document through, these catch a change that
/// makes many documents worse. A document that didn't compile or import counts as ink F1 0.
let variedCorpusMinima = (medianInkF1: 0.95, closeInkF1: 0.90, closeShare: 0.80, pageBreaks: 1.0)

func runPDFImportVariedTests(_ t: TestReport) throws {
    let fm = FileManager.default
    let compiler = try pdfImportCompiler(t, extra: ["mathptmx.sty", "mathpazo.sty"])
    let partition = ProcessInfo.processInfo.environment["BIVIO_PDF_IMPORT_VARIED"] ?? "all"
    var seeds: [UInt64] = []
    if partition != "held-out" { seeds += Array(100...139) }
    if partition != "development" { seeds += Array(7001...7030) }
    var evidence: [[String: Any]] = []
    var failedSeeds: [UInt64] = []
    var inkF1: [UInt64: Double] = [:]
    var pageBreaks: [UInt64: (reproduced: Int, modelled: Int)] = [:]
    for seed in seeds {
        let label = seed >= 7000 ? "held-out \(seed)" : "seed \(seed)"
        let dir = t.folder.appendingPathComponent("varied-\(seed)")
        let original = dir.appendingPathComponent("original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let (_, source, _, assets) = DocumentGenerator.document(seed: seed)
        try source.write(to: original.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try DocumentGenerator.corpusMetaStyle.write(to: original.appendingPathComponent("corpusmeta.sty"), atomically: true, encoding: .utf8)
        if !assets.isEmpty { try TestAssets.write(to: original) }
        let first = compiler.build(main: original.appendingPathComponent("main.tex"), output: dir.appendingPathComponent("original-build"))
        guard first.success, let a = first.pdf else { t.fail("\(label) original compile: \(first.log.suffix(800))"); failedSeeds.append(seed); continue }
        let result: PDFImport.Result
        do { result = try PDFImport.run(input: a, destination: dir.appendingPathComponent("reconstructed")) }
        catch { t.fail("\(label) import: \(error)"); failedSeeds.append(seed); continue }
        let main = result.project.appendingPathComponent("main.tex")
        let text = try String(contentsOf: main, encoding: .utf8)
        let second = compiler.build(main: main, output: dir.appendingPathComponent("reconstructed-build"))
        guard second.success, let b = second.pdf else { t.fail("\(label) reconstruction compile: \(second.log.suffix(800))"); failedSeeds.append(seed); continue }
        let comparison = try compareImportedPDFs(a, b, tex: main, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        evidence.append(["seed": seed, "partition": seed >= 7000 ? "held-out" : "development", "comparison": comparison])
        inkF1[seed] = metrics["visualInkF1", default: 0]
        let stats = result.report["stats"] as? [String: Any] ?? [:]
        pageBreaks[seed] = ((stats["pageBreaksReproduced"] as? Int) ?? 0, (stats["pageBreaksModelled"] as? Int) ?? 0)
        var ok = true
        for (name, minimum) in variedQualityMinima {
            let pass = metrics[name].map { $0 >= minimum } == true
            ok = ok && pass
            t.check(pass, "\(label) \(name) >= \(minimum) (\(metrics[name].map { String(format: "%.3f", $0) } ?? "missing"))")
        }
        if let images = metrics["imagePixelSimilarity"] {
            t.check(images >= 0.9, "\(label) image content (\(String(format: "%.3f", images)))"); ok = ok && images >= 0.9
        }
        // Every package the PDF's metadata names is loaded by the rebuilt preamble.
        let preamble = text.components(separatedBy: "\\begin{document}").first ?? ""
        if let line = source.components(separatedBy: "\n").first(where: { $0.contains("\\RecordPackages{") }),
           let open = line.range(of: "\\RecordPackages{"), let close = line[open.upperBound...].firstIndex(of: "}") {
            // "[opt,opt]name" items: drop the options (commas inside them don't separate packages).
            let list = String(line[open.upperBound..<close]).replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let missing = names.filter { !preamble.contains("{\($0)}") }
            t.check(missing.isEmpty, "\(label) metadata packages loaded\(missing.isEmpty ? "" : ": missing " + missing.joined(separator: ", "))")
            ok = ok && missing.isEmpty
        }
        if !ok { failedSeeds.append(seed) }
        t.note("\(label): words=\(String(format: "%.3f", metrics["wordSimilarity", default: 0])) pageWords=\(String(format: "%.3f", metrics["pageWordSimilarity", default: 0])) inkF1=\(String(format: "%.3f", metrics["visualInkF1", default: 0])) SSIM=\(String(format: "%.3f", metrics["visualSSIM", default: 0])) styles=\(String(format: "%.3f", metrics["styleAgreement", default: 0])) math=\(String(format: "%.3f", metrics["mathSimilarity", default: 0]))")
    }
    try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
    t.note("documents meeting every threshold: \(seeds.count - Set(failedSeeds).count) of \(seeds.count); not: \(failedSeeds.map(String.init).joined(separator: " "))")
    for (name, part) in [("development", seeds.filter { $0 < 7000 }), ("held-out", seeds.filter { $0 >= 7000 })] where !part.isEmpty {
        let values = part.map { inkF1[$0] ?? 0 }.sorted()
        let median = values.count % 2 == 1 ? values[values.count / 2] : (values[values.count / 2 - 1] + values[values.count / 2]) / 2
        let close = Double(values.filter { $0 >= variedCorpusMinima.closeInkF1 }.count) / Double(values.count)
        t.check(median >= variedCorpusMinima.medianInkF1, "\(name): median ink F1 \(String(format: "%.3f", median)) >= \(variedCorpusMinima.medianInkF1)")
        t.check(close >= variedCorpusMinima.closeShare,
                "\(name): \(String(format: "%.0f", 100 * close))% of documents at ink F1 >= \(variedCorpusMinima.closeInkF1) (at least \(String(format: "%.0f", 100 * variedCorpusMinima.closeShare))%)")
        t.note("\(name): mean ink F1 \(String(format: "%.3f", values.reduce(0, +) / Double(values.count))), lowest \(String(format: "%.3f", values.first!))")
        // The page-break model (PageBreaks.swift) must reproduce every page break of the originals it can
        // check: a wrong one means its TeX is wrong somewhere, though it may not yet change a document.
        let reproduced = part.reduce(0) { $0 + (pageBreaks[$1]?.reproduced ?? 0) }, modelled = part.reduce(0) { $0 + (pageBreaks[$1]?.modelled ?? 0) }
        let missed = part.filter { (pageBreaks[$0]?.reproduced ?? 0) < (pageBreaks[$0]?.modelled ?? 0) }
        t.check(modelled > 0 && Double(reproduced) >= variedCorpusMinima.pageBreaks * Double(modelled),
                "\(name): the page-break model reproduces \(reproduced) of the \(modelled) page breaks it checks\(missed.isEmpty ? "" : "; not in " + missed.map(String.init).joined(separator: " "))")
    }
}
