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
    try runMissingFontTests(t,cache:cache,engine:engine,root:root)
}

/// A font the cache lacks (as in caches seeded before fonts were complete) is offered on the
/// Install bar like a package, and Install fetches it: XeTeX's "Font … not loadable" (an OpenType
/// text font) and xdvipdfmx's missing glyph file (an AMS symbol font at 7pt).
func runMissingFontTests(_ t:TestReport,cache:URL,engine:Compiler,root:URL) throws {
    let inventory=PackageInventory(cache:cache)
    try require(inventory.remove(files:["lmroman9-italic.otf","msbm7.pfb"]) == 2,"Could not take the two fonts out of the scratch cache")
    let project=root.appendingPathComponent("Fonts"),italic=project.appendingPathComponent("italic.tex"),blackboard=project.appendingPathComponent("blackboard.tex")
    try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
    try "\\documentclass{article}\n\\begin{document}\n{\\small\\itshape Small italic text.}\n\\end{document}\n".write(to:italic,atomically:true,encoding:.utf8)
    try "\\documentclass{article}\n\\usepackage{amssymb}\n\\begin{document}\n$x_{\\mathbb{R}}$ Blackboard bold.\n\\end{document}\n".write(to:blackboard,atomically:true,encoding:.utf8)
    for (document,name,file) in [(italic,"lmroman9-italic","lmroman9-italic.otf"),(blackboard,"msbm7","msbm7.pfb")] {
        let stem=document.deletingPathExtension().lastPathComponent
        let failed=engine.build(main:document,output:root.appendingPathComponent("\(stem)-offline"))
        try require(!failed.success,"\(stem).tex built without \(file)")
        let found=inventory.missing(projectFiles:[document],log:failed.log)
        try require(found == [MissingPackage(name:name,file:file,available:true)] && found[0].kind == .font,"The missing font in \(stem).tex was listed as \(found): \(failed.log.suffix(1500))")
        try require(inventory.missing(projectFiles:[document],log:failed.log,fromLogOnly:true).isEmpty,"A TeX Live build's missing font should not be offered (Install can't add it to TeX Live)")
        let installed=engine.build(main:document,output:root.appendingPathComponent("\(stem)-install"),allowDownloads:true)
        try require(installed.success && inventory.installedFiles().contains(file),"Install didn't fetch \(file): \(installed.log.suffix(1500))")
        let offline=engine.build(main:document,output:root.appendingPathComponent("\(stem)-after"))
        try require(offline.success && inventory.missing(projectFiles:[document],log:offline.log).isEmpty,"\(stem).tex should build offline once \(file) is installed")
    }
    t.pass("a missing font (XeTeX's OpenType text font, xdvipdfmx's Type 1 glyphs) is offered for Install, which fetches it")
    // The other ways logs name a missing font file; TeX wraps transcript lines at 79 characters.
    let wrapped="! Font T1/lmr/m/n/10=ec-lmr10 at 10.0pt not loadable: Metric (TFM) file or inst\nalled font not found.\n"
    let encoding="warning: Could not read encoding file: cm-super-t1.enc\nwarning: Could not locate a virtual/physical font for TFM \"ecrm1000\".\nwarning: >> This font is mapped to a physical font \"sfrm1000.pfb\".\n"
    let system="! Font \\x=\"Some Family/I:mapping=tex-text\" at 10.0pt not loadable: Metric (TFM) file or installed font not found.\n! Font \\y=[./fonts/Mine.otf] at 10.0pt not loadable: Metric (TFM) file or installed font not found.\n"
    let parsed=missingFontFiles(in:wrapped+encoding+system)
    try require(parsed == [["ec-lmr10.tfm","ec-lmr10.otf","ec-lmr10.ttf"],["cm-super-t1.enc"],["sfrm1000.pfb"]],"Font reports parsed as \(parsed)")
    t.pass("font reports are read from wrapped TeX lines and xdvipdfmx warnings; system and project fonts are left alone")
}
