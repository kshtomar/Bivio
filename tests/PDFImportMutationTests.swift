import AppKit
import PDFKit

/// Deliberately broken generated outputs, one at a time. These test the comparison's sensitivity
/// independently of a corpus passing by coincidence; none of the mutations enter production code.
func runPDFImportMutationTests(_ t: TestReport) throws {
    let fm = FileManager.default, compiler = bundledCompiler()
    let project = t.folder.appendingPathComponent("baseline")
    try fm.createDirectory(at: project, withIntermediateDirectories: true)
    let main = project.appendingPathComponent("main.tex")
    let source = #"""
    \documentclass{article}
    \begin{document}
    \section{Editable heading}
    Alpha unique sentence about a stable signal.

    Beta distinct paragraph about a linear surface.
    \[\sum_{k=1}^{n} k = \frac{n(n+1)}{2}\]
    \end{document}
    """#
    try source.write(to: main, atomically: true, encoding: .utf8)
    let first = compiler.build(main: main, output: t.folder.appendingPathComponent("original-build"))
    try require(first.success, "Mutation baseline original did not compile")
    let imported = try PDFImport.run(input: first.pdf!, destination: t.folder.appendingPathComponent("imported"))
    let reconstructed = imported.project.appendingPathComponent("main.tex")
    let tex = try String(contentsOf: reconstructed, encoding: .utf8)
    let baseline = compiler.build(main: reconstructed, output: t.folder.appendingPathComponent("baseline-build"))
    try require(baseline.success, "Mutation baseline reconstruction did not compile")
    var evidence: [[String: Any]] = []
    let cases: [(String, String, String, (Double) -> Bool)] = [
        ("drop-text", tex.replacingOccurrences(of: "Alpha unique sentence about a stable signal.", with: ""), "rawWordSimilarity", { $0 < 0.95 }),
        ("reverse-reading-order", tex.replacingOccurrences(of: "Alpha unique sentence about a stable signal.", with: "TEMPORARYMARKER").replacingOccurrences(of: "Beta distinct paragraph about a linear surface.", with: "Alpha unique sentence about a stable signal.").replacingOccurrences(of: "TEMPORARYMARKER", with: "Beta distinct paragraph about a linear surface."), "rawWordSimilarity", { $0 < 0.95 }),
        ("extra-page", tex.replacingOccurrences(of: "\\end{document}", with: "\\newpage Additional erroneous page.\n\\end{document}"), "pageCountMatch", { $0 == 0 }),
        ("wrong-paper-size", tex.replacingOccurrences(of: "\\begin{document}", with: "\\usepackage[paperwidth=500bp,paperheight=700bp]{geometry}\n\\begin{document}"), "pageSizeMatch", { $0 == 0 }),
        ("wrong-font-size", tex.replacingOccurrences(of: "\\begin{document}", with: "\\begin{document}\n\\fontsize{7}{9}\\selectfont"), "sizeAgreement", { $0 < 0.9 }),
        ("shift-text", tex.replacingOccurrences(of: "\\begin{document}", with: "\\setlength{\\hoffset}{24bp}\n\\begin{document}"), "positionDxMedian", { $0 > 20 })
    ]
    for (name, broken, key, detected) in cases {
        try require(broken != tex, "Mutation \(name) did not change source")
        let dir = t.folder.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("main.tex")
        try broken.write(to: file, atomically: true, encoding: .utf8)
        let compiled = compiler.build(main: file, output: dir.appendingPathComponent("build"))
        try require(compiled.success, "Mutation \(name) must compile so fidelity checks detect it")
        let comparison = try compareImportedPDFs(baseline.pdf!, compiled.pdf!, tex: file, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        t.check(metrics[key].map(detected) == true, "planted \(name) bug detected by \(key)")
        if name == "shift-text" { t.check(metrics["visualInkF1", default: 1] < 0.75, "rendered-page comparison detects shifted text") }
        evidence.append(["mutation": name, "metric": key, "value": metrics[key] ?? -1, "comparison": comparison])
    }

    // Keep exactly the same mathematical characters while breaking their arrangement.
    for (name, broken) in [
        ("swap-sum-limits", source.replacingOccurrences(of: #"\sum_{k=1}^{n}"#, with: #"\sum_{n}^{k=1}"#)),
        ("flatten-fraction", source.replacingOccurrences(of: #"\frac{n(n+1)}{2}"#, with: #"n(n+1)2"#))
    ] {
        let dir = t.folder.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("main.tex")
        try broken.write(to: file, atomically: true, encoding: .utf8)
        let compiled = compiler.build(main: file, output: dir.appendingPathComponent("build"))
        try require(compiled.success, "Math mutation \(name) must compile")
        let comparison = try compareImportedPDFs(first.pdf!, compiled.pdf!, tex: file, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        let minimum = pdfImportQualityMinima.first { $0.0 == "mathAlignedInkF1" }!.1
        t.check(metrics["mathAlignedInkF1", default: 1] < minimum, "planted \(name) bug detected by the corpus mathAlignedInkF1 gate")
        evidence.append(["mutation": name, "metric": "mathAlignedInkF1", "value": metrics["mathAlignedInkF1"] ?? -1, "comparison": comparison])
    }

    func graphicPDF(image: Bool, vectors: Bool, swappedColour: Bool = false) -> Data {
        let drawing = "BT /F1 12 Tf 72 700 Td (Graphics fixture) Tj ET\n" + (image ? "q 96 0 0 64 72 580 cm /Im1 Do Q\n" : "") + (vectors ? "1 0 0 RG 2 w 72 500 m 190 500 l 190 540 l S\n" : "")
        let rgb: [UInt8] = swappedColour ? [0,130,0, 0,130,0, 0,130,0, 0,130,0] : [255,0,0, 255,0,0, 255,0,0, 255,0,0]
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8),
            Data("<< /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream".utf8),
            Data("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 12 >>\nstream\n".utf8) + Data(rgb) + Data("\nendstream".utf8)
        ]
        var data = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (i, object) in objects.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n".utf8)); data.append(object); data.append(Data("\nendobj\n".utf8)) }
        let xref = data.count
        data.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    let graphic = t.folder.appendingPathComponent("graphic.pdf")
    try graphicPDF(image: true, vectors: true).write(to: graphic)
    for (name, data, key) in [
        ("drop-image", graphicPDF(image: false, vectors: true), "imageCountMatch"),
        ("corrupt-image-colour", graphicPDF(image: true, vectors: true, swappedColour: true), "imagePixelSimilarity"),
        ("drop-vector-paths", graphicPDF(image: true, vectors: false), "vectorPathCountRatio")
    ] {
        let dir = t.folder.appendingPathComponent(name); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let damaged = dir.appendingPathComponent("broken.pdf"); try data.write(to: damaged)
        let comparison = try compareImportedPDFs(graphic, damaged, tex: main, folder: dir)
        let metrics = comparison["metrics"] as! [String: Double]
        t.check(metrics[key, default: 1] < 0.95, "planted \(name) bug detected by \(key)")
        evidence.append(["mutation": name, "metric": key, "value": metrics[key] ?? -1, "comparison": comparison])
    }
    try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
}
