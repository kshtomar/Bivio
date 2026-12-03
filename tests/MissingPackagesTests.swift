import AppKit
import PDFKit

/// Covers Sources/Packages.swift: builds never download; the project scan lists every missing
/// package and flags misspelt ones; a build allowed to download (the Install button) fetches
/// what the document needs, and later builds reuse it. Uses the network for enumitem.
func runMissingPackageTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let root=t.folder
    let project=root.appendingPathComponent("Project with images")
    let images=project.appendingPathComponent("images")
    try fm.createDirectory(at:images,withIntermediateDirectories:true)
    let cache=try scratchCache(in:root)
    let engine=bundledCompiler(cache:cache)
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:64,pixelsHigh:32,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let bytes=bitmap.bitmapData!
    for y in 0..<32 {for x in 0..<64 {
        let i=y*bitmap.bytesPerRow+x*4
        bytes[i]=x<32 ? 220 : 30;bytes[i+1]=80;bytes[i+2]=x<32 ? 60 : 210;bytes[i+3]=255
    }}
    try bitmap.representation(using:.png,properties:[:])!.write(to:images.appendingPathComponent("test-chart.png"))
    let main=project.appendingPathComponent("main.tex")
    let source=#"""
    \documentclass[11pt]{article}
    \usepackage{graphicx}
    \usepackage{enumitem}
    \begin{document}
    Packages and images verified.
    \begin{enumerate}[label=\Alph*.]
    \item An item formatted by enumitem.
    \end{enumerate}
    \includegraphics[width=4cm]{images/test-chart.png}
    \end{document}
    """#
    try source.write(to:main,atomically:true,encoding:.utf8)
    let missing=engine.build(main:main,output:root.appendingPathComponent("offline-before"))
    try require(!missing.success && missing.log.contains("enumitem"),"Expected an uninstalled package to fail clearly without downloading")
    let inventory=PackageInventory(cache:cache)
    try require(!inventory.installedFiles().contains("enumitem.sty"),"A build without Install downloaded enumitem")
    let projectFiles=[main,images.appendingPathComponent("test-chart.png")]
    let found=inventory.missing(projectFiles:projectFiles,log:missing.log)
    try require(found == [MissingPackage(name:"enumitem",file:"enumitem.sty",available:true)],"Missing-package scan found \(found)")
    let typo=requestedFiles(in:"\\documentclass[a4paper]{article}\n% \\usepackage{commented}\n\\usepackage[most]{tcolorbox, enumitm}\n\\usepackage{\\mypkg}\n50\\% \\usepackage{after}")
    try require(typo.map{$0.1} == ["article.cls","tcolorbox.sty","enumitm.sty","after.sty"],"Package scan parsed \(typo)")
    try require(!inventory.offeredFiles().contains("enumitm.sty") && inventory.offeredFiles().contains("tcolorbox.sty"),"Bundle index lookup failed")
    t.pass("builds never download on their own; missing packages are listed, misspelt ones flagged")
    let downloaded=engine.build(main:main,output:root.appendingPathComponent("online"),allowDownloads:true)
    try require(downloaded.success,"Automatic package download failed: \(downloaded.log)")
    try require(downloaded.log.contains("enumitem.sty"),"Download log did not identify enumitem")
    try require(PDFDocument(url:downloaded.pdf!)?.string?.contains("An item formatted by enumitem") == true,"Package output missing from PDF")
    try require(PDFDocument(url:downloaded.pdf!)?.pageCount == 1,"Image document did not render to one page")
    try require(inventory.missing(projectFiles:projectFiles,log:"").isEmpty,"enumitem still listed as missing after Install")
    t.pass("Install downloads enumitem; PNG image compiles")
    let again=engine.build(main:main,output:root.appendingPathComponent("after-install"))
    try require(again.success,"Installed package not reused: \(again.log)")
    t.pass("later builds reuse the installed package without downloading")
}
