import AppKit
import PDFKit

func runBuildFailureTests(_ app:AppController,_ t:TestReport) {
    do {try checkBuildFailures(app,t)} catch {t.fail(error.localizedDescription)}
    t.finish()
}

private func checkBuildFailures(_ app:AppController,_ t:TestReport)throws {
    let parsed=parseIssues("""
    error: chapters/A draft.tex:7: Undefined control sequence.
    warning: main.tex:9: Reference `missing' undefined
    ./main.tex:12: Missing $ inserted.
    ! Emergency stop.
    LaTeX Warning: There were undefined references.
    error: chapter:1: Undefined control sequence
    error: chapters/A draft.tex:7: Undefined control sequence.
    """)
    t.check(parsed.count == 6 && parsed[0].file == "chapters/A draft.tex" && parsed[0].line == 7 && parsed[1].severity == .warning && parsed[2].severity == .error && parsed[2].file == "main.tex" && parsed[5].file == "chapter","Tectonic and TeX Live locations, extensionless inputs, paths with spaces, severity and duplicate suppression are parsed")
    t.check(parsed[3].file.isEmpty && parsed[3].line == 0 && parsed[4].severity == .warning,"Unlocated errors and warnings do not invent source locations")
    for (message,summary) in [("Undefined control sequence.","command"),("File `figure.png' not found.","file"),("Missing $ inserted.","math"),("File ended while scanning use of \\textbf.","closed"),("Unicode character Ω not set up for use with LaTeX.","character")] {
        t.check(BuildExplanation.forMessage(message)?.summary.localizedCaseInsensitiveContains(summary) == true,"Common diagnostic has an explanation: \(message)")
    }
    t.check(BuildExplanation.forMessage("Unrecognized vendor-specific failure") == nil,"Unknown errors keep a generic explanation rather than guessing a cause")
    let warning=BuildResult(success:true,pdf:nil,log:"",seconds:0,issues:[BuildIssue(file:"",line:0,message:"Reference undefined",severity:.warning)])
    t.check(warning.explanation.summary.contains("1 warning"),"Warnings are distinguished from a failed build")
    let cancelled=BuildResult(success:false,pdf:nil,log:"",seconds:0,issues:[],cancelled:true)
    t.check(cancelled.explanation.summary == "Compilation was stopped.","Cancellation has a separate explanation")
    let unknown=BuildResult(success:false,pdf:nil,log:"vendor-specific crash",seconds:0,issues:[])
    t.check(unknown.explanation.suggestion.contains("full log"),"Unrecognized failures direct the user to the complete log")

    guard waitUntil(60,{!app.isBuilding}) else{throw failure("Initial fixture build did not finish")}
    let fm=FileManager.default,root=t.folder.appendingPathComponent("Failure Project")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let main=root.appendingPathComponent("main.tex")
    let good="\\documentclass{article}\n\\begin{document}\nWorking baseline.\n\\end{document}\n"
    try good.write(to:main,atomically:true,encoding:.utf8)
    app.auto.state = .off;app.openProject(main)
    guard waitUntil(60,{!app.isBuilding}),app.lastBuildResult?.success == true,let prior=app.lastGoodPDF else{throw failure("Baseline PDF did not build")}
    let previous=try Data(contentsOf:prior)
    func build(_ source:String)throws->BuildResult {
        app.selectFile(main)
        app.editor.insertText(source,replacementRange:NSRange(location:0,length:(app.editor.string as NSString).length))
        app.requestBuild()
        guard waitUntil(60,{!app.isBuilding}),let result=app.lastBuildResult else{throw failure("Build did not finish")}
        return result
    }
    for (body,hint) in [("\\notARealBivioCommand","command"),("Unescaped_subscript","math"),("\\textbf{Never closed","closed"),("\\input{missing-chapter}","file")] {
        let result=try build("\\documentclass{article}\n\\begin{document}\n\(body)\n\\end{document}\n")
        t.check(!result.success && result.pdf == nil && result.explanation.summary.localizedCaseInsensitiveContains(hint),"Real failure is detected and explained: \(body)")
        t.check(!app.logBox.isHidden && app.logText.string.contains(result.explanation.summary) && app.logText.string.contains(result.log),"Failure exposes its explanation and full compiler output: \(body)")
        t.check(app.lastGoodPDF == prior && (try? Data(contentsOf:prior)) == previous && !(app.agentState()["pdf_current"] as? Bool ?? true),"Failure preserves the previous PDF and marks it stale: \(body)")
        let api=app.agentBuildResult()
        t.check(api["success"] as? Bool == false && api["summary"] as? String == result.explanation.summary && api["suggestion"] as? String == result.explanation.suggestion,"MCP reports the same failure explanation: \(body)")
    }
    if let index=app.issueList.firstIndex(where:{$0.line>0 && app.diagnosticSource($0) != nil}) {
        let issue=app.issueList[index]
        _=app.textView(app.logText,clickedOnLink:"issue:\(index)",at:0)
        t.check(app.current == main && app.editor.selectedRange().length>0 && issue.line>0,"Clicking the diagnostic selects the source line")
    } else {t.fail("Missing-input failure did not provide a navigable diagnostic")}
    let outside=t.folder.appendingPathComponent("outside.tex");try "outside".write(to:outside,atomically:true,encoding:.utf8)
    t.check(app.diagnosticSource(BuildIssue(file:outside.path,line:1,message:"fake")) == nil && !app.textView(app.logText,clickedOnLink:"issue:-1",at:0),"Diagnostic links reject outside-project paths and invalid indices")

    let recovered=try build(good)
    t.check(recovered.success && app.lastGoodPDF != prior && app.agentState()["pdf_current"] as? Bool == true,"Fixing the source recovers compilation and the current PDF")
    let withWarning=try build("\\documentclass{article}\n\\begin{document}\nSee \\ref{undefined-label}.\n\\end{document}")
    t.check(withWarning.success && withWarning.issues.contains(where:{$0.severity == .warning}) && withWarning.explanation.summary.contains("warning"),"A real undefined-reference warning still produces a successful PDF and is labeled as a warning")
    let base=bundledCompiler()
    let missing=Compiler(binary:root.appendingPathComponent("not-a-compiler"),cache:base.cache).build(main:main,output:root.appendingPathComponent("missing-compiler"))
    t.check(!missing.success && missing.failure == .launch && missing.explanation.summary.contains("started"),"A missing compiler is reported as a startup failure")
    let live=try makeFakeTeXLive(in:root.appendingPathComponent("fake"),pdf:app.lastGoodPDF!)
    let script=live.bin.appendingPathComponent("latexmk")
    for invalid in [false,true] {
        let output=invalid ? "printf 'not a PDF' > \"$out/main.pdf\"" : ":"
        try "#!/bin/sh\nout=.\nfor a in \"$@\"; do case \"$a\" in -outdir=*) out=\"${a#-outdir=}\";; esac; done\n\(output)\nexit 0\n".write(to:script,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:script.path)
        let compiler=Compiler(binary:base.binary,cache:base.cache,texLive:live)
        let result=compiler.build(main:main,output:root.appendingPathComponent(invalid ? "invalid-pdf" : "absent-pdf"),engine:.pdflatex)
        t.check(!result.success && result.pdf == nil && result.failure == (invalid ? .invalidPDF : .missingPDF),"A zero exit status cannot hide \(invalid ? "unreadable" : "missing") PDF output")
    }
    let loop="\\documentclass{article}\n\\begin{document}\n\\def\\forever{\\forever}\\forever\n\\end{document}"
    try loop.write(to:main,atomically:true,encoding:.utf8)
    let timed=base.build(main:main,output:root.appendingPathComponent("timeout"),timeout:1)
    t.check(!timed.success && !timed.cancelled && timed.failure == .timeout && timed.explanation.summary.contains("time limit"),"A real runaway build is stopped and explained as a timeout")
    // The timeout used a direct compiler call; restore the fixture's disk content before
    // returning to editor-driven builds so it is not an external-edit conflict.
    try good.write(to:main,atomically:true,encoding:.utf8)
    let firstProject=t.folder.appendingPathComponent("First build fails")
    try fm.createDirectory(at:firstProject,withIntermediateDirectories:true)
    let firstMain=firstProject.appendingPathComponent("main.tex")
    try "\\documentclass{article}\n\\begin{document}\n\\unknownBivioCommand\n\\end{document}".write(to:firstMain,atomically:true,encoding:.utf8)
    app.openProject(firstMain)
    guard waitUntil(60,{!app.isBuilding}),app.lastBuildResult?.success == false else{throw failure("First-build failure fixture did not fail")}
    t.check(app.status.stringValue.contains("No PDF produced") && !app.status.stringValue.contains("kept"),"A first failed build does not claim an earlier PDF was kept")
    capture(app.window,"build-failure-explanation",t)
}

private func failure(_ message:String)->NSError {NSError(domain:"BuildFailureTests",code:1,userInfo:[NSLocalizedDescriptionKey:message])}
