import AppKit
import PDFKit

/// Covers Sources/SyncTeX.swift and the bundled synctex helper: source → PDF → source round
/// trips, repeated words, and missing mappings. No window, no network.
func runSyncTeXTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let root=t.folder
    let project=root.appendingPathComponent("Project café with spaces")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    let main=project.appendingPathComponent("main.tex"),child=project.appendingPathComponent("chapter.tex")
    try #"""
    \documentclass{article}
    \begin{document}
    Repeated word pineapple is on page one.
    \newpage
    \input{chapter}
    \end{document}
    """#.write(to:main,atomically:true,encoding:.utf8)
    try "Repeated word pineapple is also on page two.\n\nA separate final paragraph for reverse navigation.\n".write(to:child,atomically:true,encoding:.utf8)
    let engine=bundledCompiler()
    let built=engine.build(main:main,output:root.appendingPathComponent("build"))
    try require(built.success,"Sync fixture failed: \(built.log)")
    let pdf=built.pdf!,doc=PDFDocument(url:pdf)!,sync=SyncTeX(binary:Bundle.main.resourceURL!.appendingPathComponent("synctex"))
    for (file,line,expectedPage) in [(main,3,1),(child,1,2),(child,3,2)] {
        let records=sync.forward(file:file,line:line,column:16,pdf:pdf,main:main)
        try require(records.first?.page == expectedPage,"Wrong forward page for \(file.lastPathComponent):\(line): \(records)")
        let page=doc.page(at:expectedPage-1)!
        let rect=records[0].rectangle(on:page)
        try require(page.bounds(for:.mediaBox).intersects(rect),"Mapped box outside PDF page")
        let media=page.bounds(for:.mediaBox)
        let reverse=sync.reverse(page:expectedPage,point:NSPoint(x:rect.midX-media.minX,y:media.maxY-rect.midY),pdf:pdf,main:main)
        try require(reverse.first?.input == file.path && reverse.first?.line == line,"Roundtrip wrong source: \(reverse)")
        t.pass("\(file.lastPathComponent):\(line) → page \(expectedPage) → same source line")
    }
    let page=doc.page(at:1)!,text=page.string! as NSString
    let word=text.range(of:"pineapple"),selection=page.selection(for:word)!,rect=selection.bounds(for:page),media=page.bounds(for:.mediaBox)
    let clicked=sync.reverse(page:2,point:NSPoint(x:rect.midX,y:media.maxY-rect.midY),pdf:pdf,main:main)
    try require(clicked.first?.input == child.path && clicked.first?.line == 1,"Actual word coordinates mapped incorrectly")
    t.pass("repeated word on page two maps to included file, not first occurrence")
    try require(sync.forward(file:project.appendingPathComponent("missing.tex"),line:1,column:1,pdf:pdf,main:main).isEmpty,"Missing source falsely mapped")
    t.pass("absent mappings handled without false navigation")
}
