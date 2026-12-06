import AppKit
import PDFKit

func runPDFImportUITests(_ app: AppController, _ t: TestReport) {
    do {
        let original = t.folder.appendingPathComponent("original")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let source = original.appendingPathComponent("main.tex")
        try "\\documentclass{article}\n\\begin{document}\n\\section{Recovered heading}\nEditable imported prose.\n\\end{document}\n".write(to: source, atomically: true, encoding: .utf8)
        let build = bundledCompiler().build(main: source, output: t.folder.appendingPathComponent("input-build"))
        try require(build.success, "Import UI input failed to compile")
        app.auto.state = .off
        app.openProject(original)
        try require(waitUntil(60) { !app.isBuilding }, "Initial build timed out")
        let fileMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "File" }?.submenu
        t.check(fileMenu?.items.contains { $0.action == #selector(AppController.importPDF) } == true, "File menu exposes PDF import")
        var result: Result<[String: Any], Error>?
        let destination = t.folder.appendingPathComponent("edited-during-import")
        try app.beginPDFImport(input: build.pdf!, destination: destination) { result = $0 }
        app.editor.insertText("\n% New human edit\n", replacementRange: NSRange(location: (app.editor.string as NSString).length, length: 0))
        try require(waitUntil(120) { result != nil }, "Import did not complete")
        let response = try result!.get()
        t.check(response["opened"] as? Bool == false && app.project == original, "editing during reconstruction preserves the active project")
        t.check(app.editor.string.contains("New human edit"), "editing during reconstruction preserves the live source")
        t.check(FileManager.default.fileExists(atPath: destination.appendingPathComponent("main.tex").path), "completed import is available on disk")
        try app.agentSafeSave()
        result = nil
        let opened = t.folder.appendingPathComponent("opened-import")
        try app.beginPDFImport(input: build.pdf!, destination: opened) { result = $0 }
        try require(waitUntil(120) { result != nil }, "Second import did not complete")
        let response2 = try result!.get()
        t.check(response2["opened"] as? Bool == true && app.project == opened && app.main?.lastPathComponent == "main.tex", "idle import opens its main.tex as a new project")
        t.check(app.engine == .builtin && app.current == app.main, "import selects the bundled compiler and editable source")
        try require(waitUntil(60) { !app.isBuilding }, "Imported project build did not complete")
        t.check(app.lastBuildResult?.success == true && app.pdf.document?.string?.contains("Editable imported prose") == true, "normal build and PDF preview work after import")
        t.check(!app.pdfImporting, "import busy state clears")
        result = nil
        let cancelled = t.folder.appendingPathComponent("cancelled-import")
        try app.beginPDFImport(input: build.pdf!, destination: cancelled) { result = $0 }
        app.pdfImportCancellation?.cancel()
        try require(waitUntil(20) { result != nil }, "Cancelled import did not finish")
        if case .failure(let error) = result! { t.check((error as? AgentError)?.code == "IMPORT_CANCELLED", "native cancellation reports a separate cancelled outcome") }
        else { t.fail("cancelled native import succeeded") }
        t.check(!app.pdfImporting && app.project == opened && !FileManager.default.fileExists(atPath: cancelled.path), "cancelled import clears busy state and keeps the current project")
        capture(app.window, "pdf-import-project", t)

        // A drawing comes back as TikZ, which the bundled cache doesn't ship: the imported project
        // opens with TikZ on the Install bar, and nothing is downloaded on its own.
        let drawing = t.folder.appendingPathComponent("drawing.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let ctx = CGContext(drawing as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(1)
        ctx.strokeEllipse(in: CGRect(x: 40, y: 80, width: 50, height: 50))
        ctx.stroke(CGRect(x: 200, y: 80, width: 60, height: 40))
        ctx.move(to: CGPoint(x: 90, y: 105)); ctx.addLine(to: CGPoint(x: 200, y: 100)); ctx.strokePath()
        ctx.endPDFPage(); ctx.closePDF()
        result = nil
        let drawn = t.folder.appendingPathComponent("drawing-import")
        try app.beginPDFImport(input: drawing, destination: drawn) { result = $0 }
        try require(waitUntil(120) { result != nil }, "Drawing import did not complete")
        _ = try result!.get()
        let drawnSource = (try? String(contentsOf: drawn.appendingPathComponent("main.tex"), encoding: .utf8)) ?? ""
        t.check(drawnSource.contains("\\begin{tikzpicture}") && drawnSource.contains("\\usepackage{tikz}"), "a vector drawing is rebuilt as TikZ")
        try require(waitUntil(90) { !app.isBuilding }, "Drawing project build did not complete")
        t.check(app.project == drawn && app.missingPackages.contains { $0.name == "tikz" && $0.available } && !app.installBar.isHidden,
                "an imported drawing offers TikZ on the Install bar")
        t.check(!app.isInstalling, "TikZ is not installed until Install is clicked")
    } catch { t.fail("PDF import UI: \(error)") }
    t.finish()
}
