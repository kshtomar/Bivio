import AppKit
import PDFKit

/// Covers Sources/Compiler.swift: building, error parsing, timeouts, Stop, figures, and the
/// bundled Assignment 4 example. Uses installed packages only (no network).
func runCompilerTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let root=t.folder
    let engine=bundledCompiler()
    let project=root.appendingPathComponent("Project with spaces")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    let main=project.appendingPathComponent("main.tex")
    let child=project.appendingPathComponent("chapter.tex")
    let source=#"""
    \documentclass{article}
    \begin{document}
    Test document. \input{chapter}
    \end{document}
    """#
    try source.write(to:main,atomically:true,encoding:.utf8)
    try "First content, with Unicode: café.\n".write(to:child,atomically:true,encoding:.utf8)
    engine.prepareForBuild();engine.cancel()
    let cancelled=engine.build(main:main,output:root.appendingPathComponent("cancel-before-start"))
    try require(!cancelled.success && cancelled.cancelled && cancelled.log.contains("cancelled before"),"Cancellation requested before process launch was ignored")
    engine.prepareForBuild()
    t.pass("cancellation before compiler process startup is retained")
    let good=engine.build(main:main,output:root.appendingPathComponent("build-one"))
    try require(good.success,"Offline relative-file build failed: \(good.log)")
    let firstData=try Data(contentsOf:good.pdf!)
    try require(PDFDocument(url:good.pdf!)?.string?.contains("First content") == true,"PDF text not rendered")
    t.pass("offline compilation, Unicode, paths with spaces, relative inputs, PDF rendering")
    try "Second content.\n".write(to:child,atomically:true,encoding:.utf8)
    let updated=engine.build(main:main,output:root.appendingPathComponent("build-two"))
    try require(updated.success && PDFDocument(url:updated.pdf!)?.string?.contains("Second content") == true,"Dependency edit missing from PDF")
    t.pass("changed included file updates PDF")
    try "\\undefinedFolioCommand\n".write(to:child,atomically:true,encoding:.utf8)
    let failed=engine.build(main:main,output:root.appendingPathComponent("build-error"))
    try require(!failed.success && failed.pdf == nil,"Invalid LaTeX incorrectly succeeded")
    try require(failed.issues.contains{$0.line == 1 && $0.file.contains("chapter")},"Error location not parsed: \(failed.log)")
    try require(try Data(contentsOf:good.pdf!) == firstData,"Failed build changed earlier successful PDF")
    t.pass("invalid LaTeX, error file/line parsing, successful PDF preserved")
    try "\\documentclass{article}\n\\begin{document}\n\\def\\loopforever{\\loopforever}\\loopforever\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let timeout=engine.build(main:main,output:root.appendingPathComponent("build-timeout"),timeout:1)
    try require(!timeout.success && timeout.log.contains("stopped after"),"Infinite TeX build was not stopped")
    t.pass("timeout stops runaway compilation")
    try require(!timeout.cancelled,"A timeout was reported as a user cancellation")
    engine.prepareForBuild()
    DispatchQueue.global().asyncAfter(deadline:.now()+1.0){engine.cancel()}
    let stopped=engine.build(main:main,output:root.appendingPathComponent("build-stopped"),timeout:30)
    try require(!stopped.success && stopped.cancelled && stopped.seconds < 10 && stopped.log.contains("stopped by request"),"Stop during a running build was ignored")
    engine.prepareForBuild()
    t.pass("stop during a running compilation ends it and is reported as cancelled")
    let assignment=Bundle.main.resourceURL!.appendingPathComponent("Examples/Assignment 4")
    let copy=root.appendingPathComponent("Assignment 4")
    try fm.copyItem(at:assignment,to:copy)
    let original=try Data(contentsOf:copy.appendingPathComponent("assignment4_template.tex"))
    let report=engine.build(main:copy.appendingPathComponent("assignment4_template.tex"),output:root.appendingPathComponent("assignment-build"))
    try require(report.success,"Assignment offline compile failed: \(report.log)")
    try require((PDFDocument(url:report.pdf!)?.pageCount ?? 0)>=7,"Assignment PDF incomplete")
    try require(try Data(contentsOf:copy.appendingPathComponent("assignment4_template.tex")) == original,"Compiler changed assignment source")
    t.pass("complete assignment and code listings compile offline; source unchanged")
    try runFigureTests(t,engine:engine)
}

/// PNG and PDF figures compile through \\includegraphics with installed packages.
private func runFigureTests(_ t: TestReport, engine: Compiler) throws {
    let fm=FileManager.default
    let project=t.folder.appendingPathComponent("Project with images"),images=project.appendingPathComponent("images")
    try fm.createDirectory(at:images,withIntermediateDirectories:true)
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:64,pixelsHigh:32,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let bytes=bitmap.bitmapData!
    for y in 0..<32 {for x in 0..<64 {
        let i=y*bitmap.bytesPerRow+x*4
        bytes[i]=x<32 ? 220 : 30;bytes[i+1]=80;bytes[i+2]=x<32 ? 60 : 210;bytes[i+3]=255
    }}
    try bitmap.representation(using:.png,properties:[:])!.write(to:images.appendingPathComponent("test-chart.png"))
    let main=project.appendingPathComponent("main.tex")
    let source="\\documentclass[11pt]{article}\n\\usepackage{graphicx}\n\\begin{document}\nFigures verified.\n\\includegraphics[width=4cm]{images/test-chart.png}\n\\end{document}\n"
    try source.write(to:main,atomically:true,encoding:.utf8)
    let png=engine.build(main:main,output:t.folder.appendingPathComponent("figure-png"))
    try require(png.success && PDFDocument(url:png.pdf!)?.pageCount == 1 && PDFDocument(url:png.pdf!)?.string?.contains("Figures verified") == true,"PNG figure failed: \(png.log)")
    try Data(contentsOf:png.pdf!).write(to:images.appendingPathComponent("vector-figure.pdf"))
    try source.replacingOccurrences(of:"\\end{document}",with:"\\newpage\n\\includegraphics[width=10cm]{images/vector-figure.pdf}\n\\end{document}").write(to:main,atomically:true,encoding:.utf8)
    let pdf=engine.build(main:main,output:t.folder.appendingPathComponent("figure-pdf"))
    try require(pdf.success && PDFDocument(url:pdf.pdf!)?.pageCount == 2,"PDF figure failed: \(pdf.log)")
    t.pass("PNG and PDF figures compile with installed packages")
}
