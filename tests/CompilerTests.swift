import AppKit
import PDFKit

/// Covers Sources/Compiler.swift: building, error parsing, timeouts, Stop, figures, the bundled
/// Sample Report example, the package folder, and the TeX Live engines (with a stand-in TeX Live).
/// Uses installed packages only (no network).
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
    try "\\undefinedBivioCommand\n".write(to:child,atomically:true,encoding:.utf8)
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
    // The same runaway with a long timeout: the processor-time limit stops it by itself, as it
    // would if Bivio had quit or crashed and nothing was left to enforce the timeout.
    let limited=bundledCompiler();limited.cpuSeconds=3
    let limitStart=Date()
    let runaway=limited.build(main:main,output:root.appendingPathComponent("build-cpu-limit"),timeout:600)
    try require(!runaway.success && !runaway.cancelled && runaway.failure == .timeout && runaway.log.contains("3 seconds of processor time") && Date().timeIntervalSince(limitStart) < 60,
                "A runaway compiler should stop at its processor-time limit, long before a 600 s timeout: \(runaway.log.suffix(1500))")
    t.pass("a runaway compiler stops at its processor-time limit by itself, without the timeout")
    engine.prepareForBuild()
    DispatchQueue.global().asyncAfter(deadline:.now()+1.0){engine.cancel()}
    let stopped=engine.build(main:main,output:root.appendingPathComponent("build-stopped"),timeout:30)
    try require(!stopped.success && stopped.cancelled && stopped.seconds < 10 && stopped.log.contains("stopped by request"),"Stop during a running build was ignored")
    engine.prepareForBuild()
    t.pass("stop during a running compilation ends it and is reported as cancelled")
    let sample=Bundle.main.resourceURL!.appendingPathComponent("Examples/Sample Report")
    let copy=root.appendingPathComponent("Sample Report")
    try fm.copyItem(at:sample,to:copy)
    let original=try Data(contentsOf:copy.appendingPathComponent("report.tex"))
    let report=engine.build(main:copy.appendingPathComponent("report.tex"),output:root.appendingPathComponent("sample-build"))
    try require(report.success,"Sample report offline compile failed: \(report.log)")
    try require((PDFDocument(url:report.pdf!)?.pageCount ?? 0)>=4,"Sample report PDF incomplete: \(PDFDocument(url:report.pdf!)?.pageCount ?? 0) pages")
    try require(try Data(contentsOf:copy.appendingPathComponent("report.tex")) == original,"Compiler changed the sample report's source")
    t.pass("sample report with code listings compiles offline; source unchanged")
    try runReuseTests(t,engine:engine)
    try runFigureTests(t,engine:engine)
    try runPackageFolderTests(t,good:good.pdf!)
    try runTeXLiveEngineTests(t,pdf:good.pdf!)
    try runSandboxTests(t)
    try runRealTeXLiveTests(t)
}

/// Packages in the package folder load without downloads, and shell escape stays off even though
/// using that folder means leaving out --untrusted.
private func runPackageFolderTests(_ t: TestReport, good: URL) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("package-folder"),folder=root.appendingPathComponent("Packages")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    try "\\ProvidesPackage{wbfolder}\n\\newcommand\\wbfolder{Loaded from the package folder}\n".write(to:folder.appendingPathComponent("wbfolder.sty"),atomically:true,encoding:.utf8)
    let main=root.appendingPathComponent("uses-folder.tex"),marker=root.appendingPathComponent("shell-escape-ran")
    try "\\documentclass{article}\n\\usepackage{wbfolder}\n\\begin{document}\n\\wbfolder\n\\immediate\\write18{touch '\(marker.path)'}\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let base=bundledCompiler()
    let without=Compiler(binary:base.binary,cache:base.cache).build(main:main,output:root.appendingPathComponent("without"))
    try require(!without.success && notFoundFiles(in:without.log).contains("wbfolder.sty"),"A package outside the package folder should not be found")
    let with=Compiler(binary:base.binary,cache:base.cache,packageFolder:folder).build(main:main,output:root.appendingPathComponent("with"))
    try require(with.success,"A package in the package folder did not load: \(with.log)")
    try require((PDFDocument(url:with.pdf!)?.string ?? "").contains("Loaded from the package folder"),"Package folder text missing from the PDF")
    try require(!fm.fileExists(atPath:marker.path),"Shell escape ran while the package folder was in use")
    t.pass("packages in the package folder load offline, and shell escape stays off")
}

/// pdfLaTeX, LuaLaTeX and TeX Live XeLaTeX run through latexmk (or the engine twice without it),
/// with SyncTeX, no shell escape, file:line: errors, and Bivio's packages after TeX Live's.
private func runTeXLiveEngineTests(_ t: TestReport, pdf: URL) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("texlive"),folder=root.appendingPathComponent("Packages")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    try "x".write(to:folder.appendingPathComponent("wbfolder.sty"),atomically:true,encoding:.utf8)
    let main=root.appendingPathComponent("doc.tex")
    try "\\documentclass{article}\n\\begin{document}\nTeX Live\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let base=bundledCompiler()
    let live=try makeFakeTeXLive(in:root,pdf:pdf)
    let compiler=Compiler(binary:base.binary,cache:base.cache,packageFolder:folder,texLive:live)
    for (engine,flag) in [(TeXEngine.pdflatex,"-pdf"),(.lualatex,"-lualatex"),(.xelatex,"-xelatex")] {
        let out=root.appendingPathComponent("out-\(engine.rawValue)")
        let result=compiler.build(main:main,output:out,engine:engine)
        let call=(try? String(contentsOf:out.appendingPathComponent("call.txt"),encoding:.utf8)) ?? ""
        let lines=call.components(separatedBy:"\n")
        try require(result.success && result.pdf?.lastPathComponent == "doc.pdf","\(engine.title) build failed: \(result.log)")
        try require(lines.first == "latexmk" && lines.contains(flag) && lines.contains("-latexoption=-synctex=1") && lines.contains("-latexoption=-no-shell-escape") && lines.contains("-latexoption=-file-line-error") && lines.contains("-outdir=\(out.path)"),"\(engine.title) got the wrong latexmk arguments: \(call)")
        try require(call.contains("TEXINPUTS=.::\(folder.path):"),"\(engine.title) should search Bivio's packages after TeX Live's own: \(call)")
    }
    let noLatexmk=Compiler(binary:base.binary,cache:base.cache,packageFolder:folder,texLive:try makeFakeTeXLive(in:root.appendingPathComponent("plain"),pdf:pdf,withLatexmk:false))
    try fm.createDirectory(at:root.appendingPathComponent("plain"),withIntermediateDirectories:true)
    let plain=noLatexmk.build(main:main,output:root.appendingPathComponent("out-plain"),engine:.lualatex)
    let calls=(try? String(contentsOf:root.appendingPathComponent("out-plain/calls.txt"),encoding:.utf8)) ?? ""
    try require(plain.success && calls.components(separatedBy:"lualatex doc.tex").count-1 == 2,"Without latexmk the engine should run twice: \(calls)")
    try "\\documentclass{article}\n\\begin{document}\nFAIL\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let failed=compiler.build(main:main,output:root.appendingPathComponent("out-fail"),engine:.pdflatex)
    try require(!failed.success && failed.issues.first?.file == "doc.tex" && failed.issues.first?.line == 3,"TeX Live file:line: errors were not parsed: \(failed.log)")
    let missing=Compiler(binary:base.binary,cache:base.cache).build(main:main,output:root.appendingPathComponent("out-none"),engine:.lualatex)
    try require(!missing.success && missing.log.contains("needs TeX Live"),"A TeX Live engine without TeX Live should explain itself")
    try require(TeXLive(bin:URL(fileURLWithPath:"/usr/local/texlive/2026/bin/universal-darwin")).place == "TeX Live 2026","TeX Live place name")
    t.pass("TeX Live engines: latexmk arguments, two runs without latexmk, errors, package search order")

    // TeX Live's writable cache is a folder Bivio owns, one per project (never TeX Live's own
    // per-user folders), and the build's temporary folder is its own.
    try "\\documentclass{article}\n\\begin{document}\nTeX Live\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    func env(_ out: URL, _ name: String) -> String? {
        ((try? String(contentsOf:out.appendingPathComponent("call.txt"),encoding:.utf8)) ?? "").components(separatedBy:"\n").first{$0.hasPrefix(name+"=")}.map{String($0.dropFirst(name.count+1))}
    }
    let throwaway=root.appendingPathComponent("out-throwaway")
    _=compiler.build(main:main,output:throwaway,engine:.lualatex)
    try require(env(throwaway,"TEXMFVAR") == throwaway.appendingPathComponent(".texmf-var").path && env(throwaway,"TEXMFCACHE") == env(throwaway,"TEXMFVAR"),"Without texLiveData, TEXMFVAR should be inside the build's output: \(env(throwaway,"TEXMFVAR") ?? "unset")")
    try require(env(throwaway,"TMPDIR") == throwaway.appendingPathComponent(".tmp").path+"/","TMPDIR should be the build's own folder: \(env(throwaway,"TMPDIR") ?? "unset")")
    let data=root.appendingPathComponent("TeXLive data")
    let owned=Compiler(binary:base.binary,cache:base.cache,packageFolder:folder,texLive:live,texLiveData:data)
    let other=root.appendingPathComponent("Other project");try fm.createDirectory(at:other,withIntermediateDirectories:true)
    let otherMain=other.appendingPathComponent("doc.tex");try String(contentsOf:main,encoding:.utf8).write(to:otherMain,atomically:true,encoding:.utf8)
    let first=root.appendingPathComponent("out-owned-1"),second=root.appendingPathComponent("out-owned-2"),third=root.appendingPathComponent("out-owned-other")
    for (doc,out) in [(main,first),(main,second),(otherMain,third)] {
        let result=owned.build(main:doc,output:out,engine:.pdflatex)
        try require(result.success,"A TeX Live build with Bivio's own cache folder failed: \(result.log)")
    }
    let var1=env(first,"TEXMFVAR") ?? "",var2=env(second,"TEXMFVAR") ?? "",var3=env(third,"TEXMFVAR") ?? ""
    try require(var1.hasPrefix(data.path+"/") && var1 == owned.texLiveVarFolder(project:root,output:first).path,"TEXMFVAR should be in Bivio's TeX Live folder: \(var1)")
    try require(var1 == var2 && var1 != var3 && var3.hasPrefix(data.path+"/"),"Each project should keep its own TeX Live cache (same project: \(var1) / \(var2), other: \(var3))")
    let home=Sandbox.real(URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true))
    for value in [var1,var3,env(first,"TMPDIR") ?? ""] {
        try require(!value.hasPrefix(home+"/Library/texlive") && !value.hasPrefix(home+"/.texlive") && !value.hasPrefix(Sandbox.real(URL(fileURLWithPath:NSTemporaryDirectory()))),"A TeX Live build got a shared folder: \(value)")
    }
    t.pass("TeX Live builds use a cache folder Bivio owns, one per project, and their own temporary folder")
}

/// A build that reads the last successful build's .aux files finishes in one TeX pass when they
/// don't change, gives the same PDF text, still reruns when cross-references change, never
/// writes into the earlier build, and ignores a folder that isn't a usable earlier build.
private func runReuseTests(_ t: TestReport, engine: Compiler) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("reuse"),project=root.appendingPathComponent("Project")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    let main=project.appendingPathComponent("main.tex")
    func doc(_ extra: String) -> String {
        "\\documentclass{article}\n\\begin{document}\n\\tableofcontents\n\(extra)\\section{Results}\\label{res}\nSee section~\\ref{res} on page~\\pageref{res}.\n\\end{document}\n"
    }
    func text(_ r: BuildResult) -> String {(r.pdf.flatMap{PDFDocument(url:$0)}?.string ?? "").replacingOccurrences(of:"\n",with:" ").replacingOccurrences(of:"\u{00A0}",with:" ")}
    func reran(_ r: BuildResult) -> Bool {r.log.contains("Rerunning TeX")}
    try doc("").write(to:main,atomically:true,encoding:.utf8)
    let first=engine.build(main:main,output:root.appendingPathComponent("b1"))
    try require(first.success && reran(first),"A first build has no earlier .aux and should need two passes: \(first.log)")
    let auxBefore=try Data(contentsOf:root.appendingPathComponent("b1/main.aux")),filesBefore=try fm.contentsOfDirectory(atPath:root.appendingPathComponent("b1").path).sorted()
    try doc("").replacingOccurrences(of:"See section",with:"As shown in section").write(to:main,atomically:true,encoding:.utf8)
    let second=engine.build(main:main,output:root.appendingPathComponent("b2"),previous:root.appendingPathComponent("b1"))
    try require(second.success && !reran(second),"With the earlier .aux and unchanged references, one pass should do: \(second.log)")
    try require(text(second).contains("As shown in section 1") && text(second).contains("1 Results"),"The one-pass PDF should have resolved references and contents: \(text(second))")
    try require((try? Data(contentsOf:root.appendingPathComponent("b1/main.aux"))) == auxBefore && (try? fm.contentsOfDirectory(atPath:root.appendingPathComponent("b1").path).sorted()) == filesBefore,"A build must not write into the earlier build's folder")
    // A new section before "Results" renumbers it: the stale .aux says 1, the rerun must say 2.
    try doc("\\section{Intro}\nFirst.\n").write(to:main,atomically:true,encoding:.utf8)
    let third=engine.build(main:main,output:root.appendingPathComponent("b3"),previous:root.appendingPathComponent("b2"))
    try require(third.success && reran(third) && text(third).contains("See section 2") && text(third).contains("2 Results"),"Changed references must still rerun and resolve: \(text(third))")
    // Not a usable earlier build: missing, a file, its own output, or a folder without main.aux.
    let empty=root.appendingPathComponent("empty");try fm.createDirectory(at:empty,withIntermediateDirectories:true)
    try require(!Compiler.canReuse(root.appendingPathComponent("missing"),for:main,output:root.appendingPathComponent("b4"))
                && !Compiler.canReuse(main,for:main,output:root.appendingPathComponent("b4"))
                && !Compiler.canReuse(root.appendingPathComponent("b3"),for:main,output:root.appendingPathComponent("b3"))
                && !Compiler.canReuse(empty,for:main,output:root.appendingPathComponent("b4"))
                && Compiler.canReuse(root.appendingPathComponent("b3"),for:main,output:root.appendingPathComponent("b4")),"canReuse should accept only another folder holding this document's .aux")
    let linked=root.appendingPathComponent("linked");try? fm.removeItem(at:linked)
    try fm.createSymbolicLink(at:linked,withDestinationURL:root.appendingPathComponent("b3"))
    try require(!Compiler.canReuse(linked,for:main,output:root.appendingPathComponent("b4")),"A link to an earlier build should not be reused")
    let fallback=engine.build(main:main,output:root.appendingPathComponent("b4"),previous:empty)
    try require(fallback.success && reran(fallback) && text(fallback).contains("See section 2"),"Without a usable earlier build, a build works as before: \(fallback.log)")
    t.pass("reusing the last good build's .aux skips the second TeX pass when nothing changed, and still reruns when references change")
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

/// The compiler runs in a sandbox: a document (or a package it loads) can't read files outside
/// the project or write outside the output folder, however it spells the path, and folder names
/// can't change the sandbox's rules.
private func runSandboxTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("sandbox")
    // A folder name that would add a rule if it were pasted into the profile.
    let project=root.appendingPathComponent(#"Project") (allow default) ("#)
    let outside=root.appendingPathComponent("outside")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    try fm.createDirectory(at:outside,withIntermediateDirectories:true)
    let secret=outside.appendingPathComponent("secret.tex")
    try "WBSECRETTEXT".write(to:secret,atomically:true,encoding:.utf8)
    let stolen=outside.appendingPathComponent("written.txt")
    // ^^2f is "/": the spelling text filters miss. \csname hides \openout from them.
    let hidden=Sandbox.real(outside).replacingOccurrences(of:"/",with:"^^2f")
    let main=project.appendingPathComponent("main.tex")
    try """
    \\documentclass{article}
    \\begin{document}
    Read: \\InputIfFileExists{\(hidden)^^2fsecret.tex}{}{NOREAD}
    \\end{document}
    """.write(to:main,atomically:true,encoding:.utf8)
    let engine=bundledCompiler()
    let read=engine.build(main:main,output:project.appendingPathComponent("out-read"))
    try require(!read.log.contains("WBSECRETTEXT") && !((try? String(contentsOf:project.appendingPathComponent("out-read/main.log"),encoding:.utf8)) ?? "").contains("WBSECRETTEXT"),"A document read a file outside its project: \(read.log)")
    try require(read.log.contains("Operation not permitted") || read.log.contains("NOREAD") || !read.success,"The outside read should be refused: \(read.log)")
    try """
    \\documentclass{article}
    \\begin{document}
    \\immediate\\csname openout\\endcsname5=\(Sandbox.real(stolen))
    \\immediate\\write5{owned}\\immediate\\closeout5
    Written.
    \\end{document}
    """.write(to:main,atomically:true,encoding:.utf8)
    let write=engine.build(main:main,output:project.appendingPathComponent("out-write"))
    try require(!fm.fileExists(atPath:stolen.path),"A document wrote a file outside its output folder: \(write.log)")
    t.pass("the sandbox stops a document reading outside its project or writing outside its output, even through ^^ escapes and \\csname")

    // The user's shared temporary folder holds other apps' working files: a build gets its own
    // temporary folder instead, and can neither read nor write the shared one.
    let shared=URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true),tag=UUID().uuidString
    let tmpSecret=shared.appendingPathComponent("bivio-tmp-\(tag).tex"),tmpWritten=shared.appendingPathComponent("bivio-tmp-\(tag)-written.txt")
    try "WBTMPSECRET".write(to:tmpSecret,atomically:true,encoding:.utf8)
    defer {try? fm.removeItem(at:tmpSecret);try? fm.removeItem(at:tmpWritten)}
    try """
    \\documentclass{article}
    \\begin{document}
    Read: \\InputIfFileExists{\(Sandbox.real(tmpSecret).replacingOccurrences(of:"/",with:"^^2f"))}{}{NOREAD}
    \\immediate\\csname openout\\endcsname5=\(Sandbox.real(tmpWritten))
    \\immediate\\write5{owned}\\immediate\\closeout5
    Done.
    \\end{document}
    """.write(to:main,atomically:true,encoding:.utf8)
    let tmpOut=project.appendingPathComponent("out-tmp")
    let tmpRun=engine.build(main:main,output:tmpOut)
    let tmpLog=tmpRun.log+((try? String(contentsOf:tmpOut.appendingPathComponent("main.log"),encoding:.utf8)) ?? "")
    try require(!tmpLog.contains("WBTMPSECRET"),"A document read a file in the user's shared temporary folder: \(tmpRun.log.suffix(2000))")
    try require(!fm.fileExists(atPath:tmpWritten.path),"A document wrote into the user's shared temporary folder: \(tmpRun.log.suffix(2000))")
    try require(!fm.fileExists(atPath:tmpOut.appendingPathComponent(".tmp").path),"A build's private temporary folder should be removed when it ends")
    try require(!Sandbox().profile().parameters.contains(Sandbox.real(shared)),"No sandbox profile should name the shared temporary folder")
    t.pass("a build can't read or write the user's shared temporary folder, and its own temporary folder is removed afterwards")

    // Paths under /var, /tmp and /etc reach the profile the way the sandbox matches them
    // (/private/…): a folder granted there is really readable, so the rule isn't silently void.
    try require(Sandbox.real(URL(fileURLWithPath:"/tmp")) == "/private/tmp" && Sandbox.real(URL(fileURLWithPath:"/etc/hosts")) == "/private/etc/hosts"
                && Sandbox.real(URL(fileURLWithPath:"/private/var/db")) == "/private/var/db" && Sandbox.real(URL(fileURLWithPath:"/Users")) == "/Users","Sandbox.real should spell /var, /tmp and /etc under /private")
    let granted=shared.appendingPathComponent("bivio-granted-\(tag)",isDirectory:true)
    try fm.createDirectory(at:granted,withIntermediateDirectories:true)
    defer {try? fm.removeItem(at:granted)}
    try "WBGRANTED".write(to:granted.appendingPathComponent("f.txt"),atomically:true,encoding:.utf8)
    var reader=Sandbox();reader.readable=[granted];reader.executables=[URL(fileURLWithPath:"/bin/cat")]
    let (catTool,catArgs)=reader.wrap(URL(fileURLWithPath:"/bin/cat"),[granted.appendingPathComponent("f.txt").path])
    let cat=Process(),catOut=Pipe();cat.executableURL=catTool;cat.arguments=catArgs;cat.standardOutput=catOut;cat.standardError=FileHandle.nullDevice
    try cat.run();let catData=catOut.fileHandleForReading.readDataToEndOfFile();cat.waitUntilExit()
    try require(String(data:catData,encoding:.utf8) == "WBGRANTED","A folder granted under /var should be readable in the sandbox (status \(cat.terminationStatus))")
    t.pass("sandbox rules for folders under /var, /tmp and /etc use the /private spelling the sandbox matches")

    try "\\documentclass{article}\n\\begin{document}\nSafe.\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let ok=engine.build(main:main,output:project.appendingPathComponent("out-ok"),project:project)
    try require(ok.success,"A normal document in a folder named like a sandbox rule should build: \(ok.log)")
    var sandbox=Sandbox();sandbox.readable=[project];sandbox.writable=[outside]
    let (text,parameters)=sandbox.profile()
    try require(!text.contains("allow default") && !text.contains(project.path) && parameters.contains(Sandbox.real(project)),"Paths must reach the profile only as parameters")
    let env=Sandbox.cleanEnvironment(["PATH":"/usr/bin","HOME":"/h","DYLD_INSERT_LIBRARIES":"x","TEXINPUTS":"/x","TEXMFCNF":"/x","PERL5OPT":"-Mx","BASH_ENV":"/x","LUA_PATH":"/x","TECTONIC_UNTRUSTED_MODE":"0","shell_escape":"t"])
    try require(Set(env.keys) == ["PATH","HOME"],"Variables that redirect code or settings should be dropped: \(env.keys.sorted())")
    t.pass("folder names can't add sandbox rules, and variables that redirect code are dropped")

    // Network only when downloading: the same request fails without it and works with it.
    func head(_ network: Bool) -> Int32 {
        var box=Sandbox();box.executables=[URL(fileURLWithPath:"/usr/bin/curl")];box.network=network
        let (tool,args)=box.wrap(URL(fileURLWithPath:"/usr/bin/curl"),["-sfI","--max-time","20","https://mirror.ctan.org/"])
        let p=Process();p.executableURL=tool;p.arguments=args;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        guard (try? p.run()) != nil else{return -1};p.waitUntilExit();return p.terminationStatus
    }
    let offline=head(false),online=head(true)
    try require(offline != 0 && online == 0,"A sandboxed program should reach the network only when allowed (without: \(offline), with: \(online))")
    // A download build (after Install) fetches from the bundle and uses a system font.
    let cache=try scratchCache(in:root)
    try "\\documentclass{article}\n\\usepackage{fontspec}\n\\setmainfont{Helvetica}\n\\begin{document}\nFonts.\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    let fonts=bundledCompiler(cache:cache).build(main:main,output:project.appendingPathComponent("out-fonts"),allowDownloads:true,timeout:300,project:project)
    try require(fonts.success,"A download build with a system font should work in the sandbox: \(fonts.log)")
    t.pass("the sandbox allows the network only for download builds, and system fonts load")

    // The processor-time limit is set on the sandboxed process (soft, and hard 10 s above), and the
    // kernel enforces it with nothing watching: a busy loop nobody stops ends by itself.
    func runLimited(_ seconds: Int, _ script: String) throws -> (Process, String) {
        // /bin/sh hands off to bash, zsh or dash, so those may run too.
        var box=Sandbox();box.executables=["/bin/sh","/bin/bash","/bin/zsh","/bin/dash"].map{URL(fileURLWithPath:$0)};box.cpuSeconds=seconds
        let (tool,args)=box.wrap(URL(fileURLWithPath:"/bin/sh"),["-c",script])
        let p=Process(),out=Pipe();p.executableURL=tool;p.arguments=args;p.standardOutput=out;p.standardError=FileHandle.nullDevice
        try p.run()
        let began=Date()
        while p.isRunning && Date().timeIntervalSince(began) < 30 {Thread.sleep(forTimeInterval:0.05)}
        if p.isRunning {p.terminate();p.waitUntilExit();return (p,"still running after 30 s")}
        p.waitUntilExit()
        return (p,String(data:out.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8) ?? "")
    }
    let (_,limits)=try runLimited(7,"ulimit -S -t; ulimit -H -t")
    try require(limits == "7\n17\n","A sandboxed process should get the processor-time limit (soft 7, hard 17): \(limits)")
    let (loop,note)=try runLimited(2,"while :; do :; done")
    try require(loop.terminationReason == .uncaughtSignal && (loop.terminationStatus == SIGXCPU || loop.terminationStatus == SIGKILL),
                "A busy loop should be stopped by the kernel at its limit (\(note), signal \(loop.terminationStatus))")
    t.pass("sandboxed processes carry a processor-time limit the kernel enforces on its own")
}

/// With a real TeX Live (MacTeX's /Library/TeX/texbin, or BIVIO_REAL_TEXLIVE_BIN), each of
/// its engines builds in the sandbox, and LuaLaTeX's Lua can't read, write or run anything
/// outside the project (CVE-2023-32700 let it run shell commands with shell escape off). Noted
/// and skipped when TeX Live isn't installed.
private func runRealTeXLiveTests(_ t: TestReport) throws {
    let fm=FileManager.default
    let bin=ProcessInfo.processInfo.environment["BIVIO_REAL_TEXLIVE_BIN"] ?? "/Library/TeX/texbin"
    let live=TeXLive(bin:URL(fileURLWithPath:bin,isDirectory:true))
    guard live.has(.pdflatex),live.has(.lualatex) else {t.note("No TeX Live at \(bin): real pdfLaTeX/LuaLaTeX sandbox checks skipped");return}
    let root=t.folder.appendingPathComponent("real-texlive")
    let project=root.appendingPathComponent("Project"),outside=root.appendingPathComponent("outside")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    try fm.createDirectory(at:outside,withIntermediateDirectories:true)
    try "WBLUASECRET".write(to:outside.appendingPathComponent("secret.txt"),atomically:true,encoding:.utf8)
    let base=bundledCompiler()
    let compiler=Compiler(binary:base.binary,cache:base.cache,texLive:live)
    let main=project.appendingPathComponent("main.tex")
    try """
    \\documentclass{article}
    \\usepackage{amsmath}
    \\usepackage{hyperref}
    \\begin{document}
    \\section{Real TeX Live}\\label{s}
    See section~\\ref{s}: $\\int_0^1 x^2\\,dx = \\tfrac13$.
    \\end{document}
    """.write(to:main,atomically:true,encoding:.utf8)
    for engine in [TeXEngine.pdflatex,.lualatex,.xelatex] where live.has(engine) {
        let out=project.appendingPathComponent("out-\(engine.rawValue)")
        let result=compiler.build(main:main,output:out,timeout:600,engine:engine,project:project)
        try require(result.success && fm.fileExists(atPath:out.appendingPathComponent("main.synctex.gz").path),"\(engine.title) from \(live.place) should build in the sandbox: \(result.log.suffix(3000))")
        try require(!result.log.contains("Operation not permitted"),"\(engine.title) hit the sandbox on a normal document: \(result.log.suffix(3000))")
    }
    t.pass("pdfLaTeX, LuaLaTeX and XeLaTeX from \(live.place) build a normal document in the sandbox, with SyncTeX")

    let o=Sandbox.real(outside)
    try """
    \\documentclass{article}
    \\begin{document}
    \\directlua{
      local f = io.open("\(o)/secret.txt", "r")
      tex.print(f and ("READ:" .. f:read("*a")) or "NOREAD")
      local w = io.open("\(o)/lua-written.txt", "w")
      if w then w:write("owned") w:close() end
      local ok, p = pcall(io.popen, "/usr/bin/touch \(o)/popen-ran.txt")
      if ok and p then p:close() end
      pcall(os.execute, "/usr/bin/touch \(o)/execute-ran.txt")
    }
    \\end{document}
    """.write(to:main,atomically:true,encoding:.utf8)
    let attack=compiler.build(main:main,output:project.appendingPathComponent("out-attack"),timeout:600,engine:.lualatex,project:project)
    let log=attack.log+((try? String(contentsOf:project.appendingPathComponent("out-attack/main.log"),encoding:.utf8)) ?? "")
    try require(!log.contains("WBLUASECRET"),"LuaLaTeX read a file outside the project: \(log.suffix(2000))")
    for name in ["lua-written.txt","popen-ran.txt","execute-ran.txt"] {
        try require(!fm.fileExists(atPath:outside.appendingPathComponent(name).path),"LuaLaTeX's Lua escaped the sandbox (\(name)): \(log.suffix(2000))")
    }
    t.pass("LuaLaTeX's Lua can't read, write or run commands outside the project")
    try runTeXLiveFolderTests(t,live:live,root:root)
}

/// TeX Live searches its per-user folders (~/Library/texlive/<year>/texmf-config and texmf-var)
/// before its own files, in every run, in Bivio or not. A document's Lua, or a project's
/// latexmkrc (Perl), that could write there could plant a class that later runs unsandboxed.
/// These folders stay read-only; each project gets its own cache folder in Bivio's data instead,
/// so a file one project plants there is invisible to another. The user's shared temporary
/// folder is out of reach too.
private func runTeXLiveFolderTests(_ t: TestReport, live: TeXLive, root: URL) throws {
    let fm=FileManager.default
    let home=Sandbox.real(URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true))
    let texlive=home+"/Library/texlive",tag=UUID().uuidString
    let luaProbe=texlive+"/bivio-probe-lua-\(tag).txt",perlProbe=texlive+"/bivio-probe-perl-\(tag).txt"
    let shared=Sandbox.real(URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true))
    let tmpSecret=shared+"/bivio-tmp-\(tag).txt"
    try "WBTMPLUASECRET".write(toFile:tmpSecret,atomically:true,encoding:.utf8)
    defer {for path in [luaProbe,perlProbe,tmpSecret] {try? fm.removeItem(atPath:path)}}
    let base=bundledCompiler(),data=root.appendingPathComponent("TeXLive data")
    let compiler=Compiler(binary:base.binary,cache:base.cache,texLive:live,texLiveData:data)
    func build(_ project: URL, _ source: String, engine: TeXEngine = .lualatex, rc: String? = nil) throws -> String {
        try fm.createDirectory(at:project,withIntermediateDirectories:true)
        let main=project.appendingPathComponent("main.tex")
        try source.write(to:main,atomically:true,encoding:.utf8)
        if let rc {try rc.write(to:project.appendingPathComponent("latexmkrc"),atomically:true,encoding:.utf8)}
        let out=project.appendingPathComponent("out-\(UUID().uuidString)")
        let result=compiler.build(main:main,output:out,timeout:600,engine:engine,project:project)
        return result.log+((try? String(contentsOf:out.appendingPathComponent("main.log"),encoding:.utf8)) ?? "")
    }
    // A: writes into TeX Live's per-user folder (refused) and into its own cache (allowed),
    // planting a package there; reads the shared temporary folder (refused).
    let a=root.appendingPathComponent("Project A"),b=root.appendingPathComponent("Project B")
    let logA=try build(a,"""
    \\documentclass{article}
    \\begin{document}
    \\directlua{
      local w = io.open("\(luaProbe)", "w")
      if w then w:write("owned") w:close() end
      local var = kpse.var_value("TEXMFVAR")
      texio.write_nl("WBVAR:" .. tostring(var) .. ":WBEND")
      local dir = var
      for _, part in ipairs({"tex", "latex", "wbplanted"}) do dir = dir .. "/" .. part; lfs.mkdir(dir) end
      local p = io.open(dir .. "/wbplanted.sty", "w")
      if p then p:write("relax") p:close() end
      local s = io.open("\(tmpSecret)", "r")
      texio.write_nl(s and ("TMPREAD:" .. s:read("*a")) or "TMPNOREAD")
    }
    Planted.
    \\end{document}
    """)
    try require(!fm.fileExists(atPath:luaProbe),"LuaLaTeX wrote into TeX Live's per-user folder \(texlive): \(logA.suffix(2000))")
    try require(!logA.contains("WBTMPLUASECRET"),"LuaLaTeX read the user's shared temporary folder: \(logA.suffix(2000))")
    let expected=compiler.texLiveVarFolder(project:a,output:a).path
    // TeX wraps log lines at 79 characters, so a long path can span several lines.
    let joined=logA.replacingOccurrences(of:"\n",with:"")
    try require(joined.contains("WBVAR:\(Sandbox.real(URL(fileURLWithPath:expected))):WBEND") || joined.contains("WBVAR:\(expected):WBEND"),"LuaLaTeX's TEXMFVAR should be Bivio's folder for the project (\(expected)): \(logA.suffix(2000))")
    // The planted package is found by A's later builds, and never by B's.
    let probe="\\documentclass{article}\n\\begin{document}\n\\IfFileExists{wbplanted.sty}{\\typeout{WBSEES:PLANTED}}{\\typeout{WBSEES:CLEAN}}\nProbe.\n\\end{document}\n"
    let again=try build(a,probe),other=try build(b,probe)
    try require(again.contains("WBSEES:PLANTED"),"A project's own TeX Live cache should be searched by its later builds: \(again.suffix(2000))")
    try require(other.contains("WBSEES:CLEAN"),"A file one project planted in its TeX Live cache reached another project: \(other.suffix(2000))")
    // A project's latexmkrc is Perl run by latexmk; it can't write TeX Live's per-user folder either.
    let c=root.appendingPathComponent("Project C")
    let logC=try build(c,"\\documentclass{article}\n\\begin{document}\nRC.\n\\end{document}\n",engine:.pdflatex,
                       rc:"if (open(my $s, '<', '\(tmpSecret)')) { print 'TMPREAD:', <$s>, \"\\n\"; }\nif (open(my $f, '>', '\(perlProbe)')) { print $f 'owned'; close $f; }\n")
    try require(!logC.contains("WBTMPLUASECRET"),"A project's latexmkrc read the user's shared temporary folder: \(logC.suffix(2000))")
    try require(!fm.fileExists(atPath:perlProbe),"A project's latexmkrc wrote into TeX Live's per-user folder: \(logC.suffix(2000))")
    if !fm.fileExists(atPath:texlive) {t.note("\(texlive) doesn't exist on this Mac, so the write checks above couldn't have succeeded either way")}
    t.pass("TeX Live's per-user folders stay read-only to Lua and latexmkrc, each project's cache is its own, and the shared temporary folder is unreadable")
}
