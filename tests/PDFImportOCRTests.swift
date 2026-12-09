import AppKit
import PDFKit

func runPDFImportOCRTests(_ t: TestReport) throws {
    let fm = FileManager.default, compiler = bundledCompiler()
    // A page recognition can't read is reported with the reason, not taken for a page without text
    // (the import adds it to the report's warnings). A zero-size page can't be drawn for Vision.
    // First, so that a slow Vision can't keep this check from running.
    let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                   "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 0 0] /Contents 4 0 R /Resources << >> >>",
                   "<< /Length 0 >>\nstream\n\nendstream"]
    var zeroPage = "%PDF-1.4\n", offsets: [Int] = []
    for (i, object) in objects.enumerated() { offsets.append(zeroPage.utf8.count); zeroPage += "\(i + 1) 0 obj\n\(object)\nendobj\n" }
    let xref = zeroPage.utf8.count
    zeroPage += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
    zeroPage += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    var failures: [String] = []
    if let zero = PDFDocument(data: Data(zeroPage.utf8)) {
        let pages = try PDFOCR.recognize(zero, deadline: Date().addingTimeInterval(60), cancellation: nil, failures: &failures)
        t.check(pages.isEmpty && failures == ["page 1: it couldn't be drawn for recognition"], "a page recognition can't read is reported with the reason (\(failures))")
    } else { t.fail("PDFKit didn't open the zero-size page") }

    let original = t.folder.appendingPathComponent("original")
    try fm.createDirectory(at: original, withIntermediateDirectories: true)
    let main = original.appendingPathComponent("main.tex")
    let source = #"""
    \documentclass[12pt]{article}
    \usepackage[margin=1in]{geometry}
    \usepackage{fontspec}
    \setmainfont{Helvetica}
    \begin{document}
    \section{Optical recovery}
    Scanned text remains editable. This page contains clear sentences with familiar words.
    We can edit the recovered words and compile the result.
    \end{document}
    """#
    try source.write(to: main, atomically: true, encoding: .utf8)
    let build = compiler.build(main: main, output: t.folder.appendingPathComponent("original-build"))
    try require(build.success, "OCR source fixture did not compile")
    let page = PDFDocument(url: build.pdf!)!.page(at: 0)!
    var box = page.bounds(for: .mediaBox)
    let width = Int(box.width * 2), height = Int(box.height * 2)
    let raster = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    raster.setFillColor(CGColor(gray: 1, alpha: 1)); raster.fill(CGRect(x: 0, y: 0, width: width, height: height))
    raster.scaleBy(x: 2, y: 2); page.draw(with: .mediaBox, to: raster)
    let image = raster.makeImage()!
    // The PDF is written in memory and saved once its context is gone: a file consumer may finish
    // the file only when it is released, after the checks below have read it.
    let scan = t.folder.appendingPathComponent("scan.pdf")
    let data = NSMutableData()
    do {
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let pdf = CGContext(consumer: consumer, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil); pdf.draw(image, in: box); pdf.endPDFPage(); pdf.closePDF()
    }
    try (data as Data).write(to: scan, options: .atomic)
    let scanned = PDFDocument(url: scan)
    let characters = scanned?.page(at: 0)?.numberOfCharacters
    t.check(characters == 0, "OCR input genuinely has no text layer (\(scanned == nil ? "the scan didn't open" : "\(characters ?? -1) characters"))")
    let scanDocument = PDFDocument(url: scan)!
    if let nativeImage = PDFOCR.renderForRecognition(scanDocument.page(at: 0)!) {
        try NSBitmapImageRep(cgImage: nativeImage).representation(using: .png, properties: [:])!.write(to: t.folder.appendingPathComponent("native-ocr-input.png"))
    }
    let recognized = try PDFOCR.recognize(scanDocument, deadline: Date().addingTimeInterval(60), cancellation: nil)
    for result in recognized { for line in result.lines { t.note("OCR \(line.text) at \(line.x),\(line.y) \(line.width)x\(line.height) font=\(line.fontSize ?? 0) bold=\(line.bold ?? false)") } }
    let imported = try PDFImport.run(input: scan, destination: t.folder.appendingPathComponent("reconstructed"))
    let recovered = imported.project.appendingPathComponent("main.tex")
    let tex = try String(contentsOf: recovered, encoding: .utf8)
    let reached = imported.report["ocrPages"] as? [Int] == [1]
    t.check(reached, "native Vision text reaches the strict reconstruction helper" + (reached ? "" : " (import warnings: \(imported.report["warnings"] as? [String] ?? []))"))
    t.check(tex.contains("Scanned") && tex.contains("editable") && tex.contains("familiar"), "scanned prose becomes real editable text")
    t.check(!tex.contains("\\includegraphics"), "the scan is not substituted for editable text as a page image")
    t.check((try? fm.contentsOfDirectory(atPath: imported.project.appendingPathComponent("images").path).count) == 1, "embedded scan is retained as a separate reference asset")
    let roundtrip = compiler.build(main: recovered, output: t.folder.appendingPathComponent("reconstructed-build"))
    try require(roundtrip.success, "OCR reconstruction did not compile: \(roundtrip.log.suffix(1200))")
    let comparison = try compareImportedPDFs(build.pdf!, roundtrip.pdf!, tex: recovered, folder: t.folder)
    let metrics = comparison["metrics"] as! [String: Double]
    t.check(metrics["rawWordSimilarity", default: 0] >= 0.95, "OCR recovers >=95% ordered words against the pre-rasterization ground truth")
    t.check(metrics["pageCountMatch"] == 1 && metrics["pageSizeMatch"] == 1, "OCR reconstruction retains page count and size")
    try tex.replacingOccurrences(of: "Scanned", with: "Edited").write(to: recovered, atomically: true, encoding: .utf8)
    let edited = compiler.build(main: recovered, output: t.folder.appendingPathComponent("edited-build"))
    t.check(edited.success && edited.pdf.flatMap { PDFDocument(url: $0)?.string }?.contains("Edited") == true, "editing recognized scan text changes the compiled result")
    try JSONSerialization.data(withJSONObject: ["ground_truth": "generated text PDF, rasterized before import", "comparison": comparison], options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
    let pictures = t.folder.appendingPathComponent("screenshots")
    try fm.createDirectory(at: pictures, withIntermediateDirectories: true)
    for file in try fm.contentsOfDirectory(at: t.folder.appendingPathComponent("pages"), includingPropertiesForKeys: nil) {
        try fm.copyItem(at: file, to: pictures.appendingPathComponent(file.lastPathComponent))
    }
}
