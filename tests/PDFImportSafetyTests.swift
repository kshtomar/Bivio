import AppKit
import PDFKit

/// A tiny PDF assembler makes malformed/hostile metadata reproducible without external fixtures.
func importFixturePDF(stream: String, info: String = "", width: Int = 612, height: Int = 792) -> Data {
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream",
        "<< \(info) >>"
    ]
    var data = Data("%PDF-1.4\n".utf8), offsets = [0]
    for (i, object) in objects.enumerated() {
        offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n\(object)\nendobj\n".utf8))
    }
    let xref = data.count
    data.append(Data("xref\n0 \(objects.count+1)\n0000000000 65535 f \n".utf8))
    for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
    data.append(Data("trailer\n<< /Size \(objects.count+1) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
    return data
}

func runPDFImportSafetyTests(_ t: TestReport) throws {
    let fm = FileManager.default
    let input = t.folder.appendingPathComponent("metadata.pdf")
    let commands = "BT /F1 12 Tf 72 700 Td (Ordinary editable text.) Tj ET"
    // Newlines in comments, executable package options, class injection and a raw preamble must
    // never become source instructions. PDF strings escape backslashes once at the PDF layer.
    let metadata = #"""
    /Creator (producer\n\\input\{outside-secret\})
    /BivioPackages (amsmath, bivio-nonexistent-metadata-style, [\\input\{outside-secret\}]graphicx)
    /LaTeXPreamble (\\input\{outside-secret\})
    /ClassOptions (oneside, 11pt, ]\\input\{outside-secret\})
    """#
    try importFixturePDF(stream: commands, info: metadata).write(to: input)
    let imported = try PDFImport.run(input: input, destination: t.folder.appendingPathComponent("safe-metadata"))
    let main = imported.project.appendingPathComponent("main.tex")
    let tex = try String(contentsOf: main, encoding: .utf8)
    let uncommented = tex.components(separatedBy: "\n").filter { !$0.hasPrefix("%") }.joined(separator: "\n")
    t.check(!uncommented.contains("outside-secret") && !uncommented.contains("\\input"), "PDF metadata cannot inject preamble commands or break comments")
    t.check(tex.contains("\\usepackage{amsmath}"), "safe package metadata is used")
    let build = bundledCompiler().build(main: main, output: t.folder.appendingPathComponent("metadata-build"))
    t.check(build.success, "sanitized non-LaTeX PDF compiles with bundled compiler")
    t.check(build.log.contains("bivio-nonexistent-metadata-style") && build.log.contains("skipped"), "missing advisory metadata packages warn without breaking recovered content")
    let link = t.folder.appendingPathComponent("linked-project")
    try fm.createSymbolicLink(at: link, withDestinationURL: imported.project)
    do { _ = try PDFImport.run(input: input, destination: link); t.fail("symlink output accepted") }
    catch { t.pass("symlink destination rejected") }
    t.check(try String(contentsOf: main, encoding: .utf8) == tex, "symlink rejection preserves existing source")
    let blank = t.folder.appendingPathComponent("blank.pdf")
    try importFixturePDF(stream: "").write(to: blank)
    let empty = try PDFImport.run(input: blank, destination: t.folder.appendingPathComponent("blank-project"))
    t.check((empty.report["warnings"] as? [String])?.contains { $0.contains("No extractable text") } == true, "PDFs without recoverable text explicitly report the OCR limitation")
    let blankBuild = bundledCompiler().build(main: empty.project.appendingPathComponent("main.tex"), output: t.folder.appendingPathComponent("blank-build"))
    t.check(blankBuild.success && blankBuild.pdf.flatMap { PDFDocument(url: $0)?.pageCount } == 1, "a blank input produces a buildable blank page")
    let bad = t.folder.appendingPathComponent("broken.pdf"); try Data("broken".utf8).write(to: bad)
    do { _ = try PDFImport.run(input: bad, destination: t.folder.appendingPathComponent("failed")); t.fail("malformed PDF accepted") }
    catch { t.pass("malformed input fails") }
    t.check(!fm.fileExists(atPath: t.folder.appendingPathComponent("failed").path), "malformed input leaves no project")
    let timeout = t.folder.appendingPathComponent("timeout")
    do { _ = try PDFImport.run(input: input, destination: timeout, timeout: 0); t.fail("expired import succeeded") }
    catch { t.pass("time-limited import stops its helper") }
    t.check(!fm.fileExists(atPath: timeout.path), "timed-out import leaves no project")
    let masked = t.folder.appendingPathComponent("masked-images.pdf")
    try importMaskedImagesPDF().write(to: masked)
    let maskProject = try PDFImport.run(input: masked, destination: t.folder.appendingPathComponent("masked-project"))
    let images = try fm.contentsOfDirectory(at: maskProject.project.appendingPathComponent("images"), includingPropertiesForKeys: nil)
    let imageContents = try images.map { try Data(contentsOf: $0) }
    t.check(images.count == 2 && Set(imageContents).count == 2, "same-size images retain distinct soft masks and are not deduplicated together")
    let maskMain = maskProject.project.appendingPathComponent("main.tex")
    let maskBuild = bundledCompiler().build(main: maskMain, output: t.folder.appendingPathComponent("mask-build"))
    try require(maskBuild.success, "Extracted transparent images failed to compile")
    let cmp = try compareImportedPDFs(masked, maskBuild.pdf!, tex: maskMain, folder: t.folder)
    let metrics = cmp["metrics"] as! [String: Double]
    t.check(metrics["pageCountMatch"] == 1 && metrics["pageSizeMatch"] == 1, "sparse image layouts retain page count and media size")
    t.check(metrics["imagePlacementIoU", default: 0] > 0.95 && metrics["visualInkF1", default: 0] > 0.95, "sparse image positions and rendered page remain close to the original")
    t.check(metrics["imageCountMatch"] == 1 && metrics["imagePixelSimilarity", default: 0] > 0.999, "embedded image count and decoded RGBA content survive compilation")
    try JSONSerialization.data(withJSONObject: cmp, options: [.prettyPrinted, .sortedKeys]).write(to: t.folder.appendingPathComponent("results.json"))
    let slow = t.folder.appendingPathComponent("dense.pdf")
    try importFixturePDF(stream: String(repeating: commands + "\n", count: 10000)).write(to: slow)
    do { _ = try PDFImport.run(input: slow, destination: t.folder.appendingPathComponent("running-timeout"), timeout: 0.01); t.fail("dense import ignored running timeout") }
    catch { t.check((error as? AgentError)?.code == "IMPORT_TIMEOUT", "running helper is terminated on wall-clock timeout") }
    t.check(!fm.fileExists(atPath: t.folder.appendingPathComponent("running-timeout").path), "interrupted helper publishes no partial project")
    let cancellation = PDFImportCancellation(); cancellation.cancel()
    do { _ = try PDFImport.run(input: input, destination: t.folder.appendingPathComponent("cancelled"), cancellation: cancellation); t.fail("cancelled import started") }
    catch { t.pass("cancellation before process launch prevents import") }
    // Exercise the helper/native trust boundary directly, including states a compromised
    // decoder could leave. No external path may become a trusted editable project file.
    let boundary = t.folder.appendingPathComponent("handoff-boundary")
    try fm.createDirectory(at: boundary, withIntermediateDirectories: true)
    let outside = boundary.appendingPathComponent("outside.tex")
    try AppController.starter.write(to: outside, atomically: true, encoding: .utf8)
    func fixture(_ name: String) throws -> URL {
        let folder = boundary.appendingPathComponent(name)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try AppController.starter.write(to: folder.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try Data("{\"pages\":1}".utf8).write(to: folder.appendingPathComponent("import-report.json"))
        return folder
    }
    func rejected(_ folder: URL, _ label: String) {
        do { _ = try PDFImport.validateOutput(folder); t.fail("accepted " + label) }
        catch { t.pass("rejects " + label + " before project publication") }
    }
    let valid = try fixture("valid")
    t.check(try PDFImport.validateOutput(valid)["pages"] as? Int == 1, "ordinary complete helper output is accepted")
    let rootLink = boundary.appendingPathComponent("linked-root")
    try fm.createSymbolicLink(at: rootLink, withDestinationURL: valid)
    rejected(rootLink, "symlinked output directory")
    let sourceLink = try fixture("source-link")
    try fm.removeItem(at: sourceLink.appendingPathComponent("main.tex"))
    try fm.createSymbolicLink(at: sourceLink.appendingPathComponent("main.tex"), withDestinationURL: outside)
    rejected(sourceLink, "symlinked source")
    let hardLink = try fixture("hard-link")
    try fm.removeItem(at: hardLink.appendingPathComponent("main.tex"))
    try fm.linkItem(at: outside, to: hardLink.appendingPathComponent("main.tex"))
    rejected(hardLink, "hard-linked source")
    let reportLink = try fixture("report-link")
    try fm.removeItem(at: reportLink.appendingPathComponent("import-report.json"))
    try fm.createSymbolicLink(at: reportLink.appendingPathComponent("import-report.json"), withDestinationURL: outside)
    rejected(reportLink, "symlinked report")
    let folderLink = try fixture("folder-link")
    try fm.createSymbolicLink(at: folderLink.appendingPathComponent("images"), withDestinationURL: valid)
    rejected(folderLink, "symlinked asset directory")
    let assetLink = try fixture("asset-link"), imageFolder = assetLink.appendingPathComponent("images")
    try fm.createDirectory(at: imageFolder, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: imageFolder.appendingPathComponent("image1.png"), withDestinationURL: outside)
    rejected(assetLink, "symlinked image asset")
    let unknown = try fixture("unexpected-file")
    try Data().write(to: unknown.appendingPathComponent("unexpected.command"))
    rejected(unknown, "unexpected helper files")
    let internalFolder = try fixture("internal-folder")
    try fm.createDirectory(at: internalFolder.appendingPathComponent(".bivio"), withIntermediateDirectories: false)
    rejected(internalFolder, "preexisting helper-controlled project settings")
    let encoding = try fixture("invalid-encoding")
    try Data([0xff, 0xfe]).write(to: encoding.appendingPathComponent("main.tex"))
    rejected(encoding, "invalid source encoding")
    let truncated = try fixture("truncated")
    try "\\documentclass{article}".write(to: truncated.appendingPathComponent("main.tex"), atomically: false, encoding: .utf8)
    rejected(truncated, "incomplete source")
    func enlarge(_ file: URL, _ count: Int) throws {
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(count))
    }
    let bigReport = try fixture("big-report")
    try enlarge(bigReport.appendingPathComponent("import-report.json"), Tuning.PDFImport.maxReportBytes + 1)
    rejected(bigReport, "oversized report")
    let bigSource = try fixture("big-source")
    try enlarge(bigSource.appendingPathComponent("main.tex"), Tuning.PDFImport.maxSourceBytes + 1)
    rejected(bigSource, "oversized source")
    let bigAssets = try fixture("big-assets"), assetsFolder = bigAssets.appendingPathComponent("images")
    try fm.createDirectory(at: assetsFolder, withIntermediateDirectories: false)
    for n in 1...2 {
        let image = assetsFolder.appendingPathComponent("image\(n).png")
        try Data().write(to: image)
        try enlarge(image, Tuning.PDFImport.maxAssetBytes / 2 + 1)
    }
    rejected(bigAssets, "oversized combined assets")
    t.check(try String(contentsOf: outside, encoding: .utf8) == AppController.starter, "unsafe output rejection never changes the linked outside fixture")
    // Positive and negative controls exercise the kernel policy: the same harmless probe
    // successfully forks under compiler policy and receives EPERM under parser policy.
    let forkSource = boundary.appendingPathComponent("fork-probe.c")
    try "#include <unistd.h>\n#include <errno.h>\n#include <sys/wait.h>\nint main(void) { pid_t p=fork(); if(p<0) return errno==EPERM ? 0 : 2; if(p==0) _exit(0); int status=0; waitpid(p,&status,0); return 1; }\n".write(to: forkSource, atomically: false, encoding: .utf8)
    let forkBinary = boundary.appendingPathComponent("fork-probe")
    let clang = Process(); clang.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
    clang.arguments = [forkSource.path, "-o", forkBinary.path]; try clang.run(); clang.waitUntilExit()
    try require(clang.terminationStatus == 0, "Could not build the sandbox fork probe")
    func forkProbe(allowed: Bool) throws -> Int32 {
        var sandbox = Sandbox(); sandbox.executables = [forkBinary]; sandbox.allowProcessFork = allowed
        let (executable, arguments) = sandbox.wrap(forkBinary, [])
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        try process.run(); process.waitUntilExit(); return process.terminationStatus
    }
    t.check(try forkProbe(allowed: true) == 1, "compiler sandbox retains existing child-process support")
    t.check(try forkProbe(allowed: false) == 0, "PDF parser sandbox denies fork at the kernel boundary")
    let leftovers = try fm.contentsOfDirectory(atPath: t.folder.path).filter { $0.hasPrefix(".bivio-import-") }
    t.check(leftovers.isEmpty, "staging folders are cleaned after success and failure")
}

/// Equal-size image objects with different soft masks must retain their own alpha channels.
func importMaskedImagesPDF() -> Data {
    let stream = "BT /F1 12 Tf 72 700 Td (Two transparent images.) Tj ET\nq 96 0 0 64 72 580 cm /Im1 Do Q\nq 96 0 0 64 200 580 cm /Im2 Do Q\n"
    let rgb = Data([UInt8](repeating: 0, count: 12).enumerated().map { $0.offset % 3 == 0 ? UInt8(255) : UInt8(0) })
    func image(_ mask: Int) -> Data { Data("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask \(mask) 0 R /Length 12 >>\nstream\n".utf8) + rgb + Data("\nendstream".utf8) }
    func mask(_ bytes: [UInt8]) -> Data { Data("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 4 >>\nstream\n".utf8) + Data(bytes) + Data("\nendstream".utf8) }
    let objects = [
        Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
        Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R /Im2 7 0 R >> >> /Contents 5 0 R >>".utf8),
        Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8),
        Data("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream".utf8),
        image(8), image(9), mask([0,255,0,255]), mask([255,0,255,0])
    ]
    var data = Data("%PDF-1.4\n".utf8), offsets = [0]
    for (i, object) in objects.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n".utf8)); data.append(object); data.append(Data("\nendobj\n".utf8)) }
    let xref = data.count
    data.append(Data("xref\n0 10\n0000000000 65535 f \n".utf8))
    for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
    data.append(Data("trailer\n<< /Size 10 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
    return data
}
