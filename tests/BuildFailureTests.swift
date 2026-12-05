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
    checkReasons(t)

    guard waitUntil(60,{!app.isBuilding}) else{throw failure("Initial fixture build did not finish")}
    let fm=FileManager.default,root=t.folder.appendingPathComponent("Failure Project")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let main=root.appendingPathComponent("main.tex")
    let good="\\documentclass{article}\n\\begin{document}\nWorking baseline.\n\\end{document}\n"
    try good.write(to:main,atomically:true,encoding:.utf8)
    app.auto.state = .off;app.openProject(main)
    guard waitUntil(60,{!app.isBuilding}),app.lastBuildResult?.success == true,let prior=app.lastGoodPDF else{throw failure("Baseline PDF did not build")}
    let previous=try Data(contentsOf:prior)
    guard let strip=app.failureStrip else{throw failure("The window has no failure strip")}
    t.check(strip.isHidden,"No failure strip while the document builds")
    app.setLogVisible(false)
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
        t.check(!strip.isHidden && strip.titleLabel.stringValue == result.reason?.title && strip.hintLabel.stringValue.hasPrefix(result.reason?.hint ?? "-") && app.logBox.isHidden,"The failure's reason shows in the strip above the PDF, and the build log stays closed: \(body)")
        t.check(app.logText.string.contains(result.explanation.summary) && app.logText.string.contains(result.log),"The build log keeps the explanation and the full compiler output: \(body)")
        t.check(app.lastGoodPDF == prior && (try? Data(contentsOf:prior)) == previous && !(app.agentState()["pdf_current"] as? Bool ?? true),"Failure preserves the previous PDF and marks it stale: \(body)")
        let api=app.agentBuildResult()
        t.check(api["success"] as? Bool == false && api["summary"] as? String == result.explanation.summary && api["suggestion"] as? String == result.explanation.suggestion,"MCP reports the same failure explanation: \(body)")
    }
    capture(app.window,"failure-strip",t)
    let windowSize=app.window.contentView!.bounds.size
    for size in [NSSize(width:1000,height:680),NSSize(width:1440,height:900)] {
        app.window.setContentSize(size);app.window.contentView?.layoutSubtreeIfNeeded()
        let box=windowRect(strip),details=windowRect(strip.detailsButton),hint=windowRect(strip.hintLabel),title=windowRect(strip.titleLabel),pdf=windowRect(app.pdf)
        t.check(details.minX>=box.minX && details.maxX<=box.maxX && title.maxX<=details.minX && hint.minY>=box.minY && hint.maxY<=box.maxY && hint.height>=10 && box.height<90 && pdf.maxY<=box.minY+1 && abs(box.width-pdf.width)<2,"At \(Int(size.width))×\(Int(size.height)) the strip spans the preview above the PDF, with its title, hint and Details inside it (strip \(box), details \(details), hint \(hint), pdf \(pdf))")
    }
    app.window.setContentSize(windowSize);app.window.contentView?.layoutSubtreeIfNeeded()
    // The last failure was \input{missing-chapter} on line 3: the strip links to that line.
    app.editor.setSelectedRange(NSRange(location:0,length:0))
    strip.locationButton.performClick(nil)
    let atLine=(app.editor.string as NSString).substring(with:app.editor.selectedRange())
    t.check(!strip.locationButton.isHidden && strip.locationButton.isEnabled && strip.locationButton.text == "main.tex, line 3" && app.current == main && atLine.contains("\\input{missing-chapter}"),"The strip's location opens the line the compiler stopped on (\(strip.locationButton.text))")
    strip.detailsButton.performClick(nil)
    t.check(app.logVisible && !app.logBox.isHidden && strip.detailsButton.text == "Hide Details" && app.logMenuItem.state == .on,"Details opens the build log")
    strip.detailsButton.performClick(nil)
    t.check(!app.logVisible && app.logBox.isHidden && strip.detailsButton.text == "Details","Hide Details closes it again")
    // While the next build runs (as when typing with Auto Compile on), the strip stays.
    app.requestBuild()
    t.check(app.isBuilding && !strip.isHidden,"The strip stays while the document builds again")
    guard waitUntil(60,{!app.isBuilding}) else{throw failure("Rebuild did not finish")}
    checkStripColor(app,strip,t)
    if let index=app.issueList.firstIndex(where:{$0.line>0 && app.diagnosticSource($0) != nil}) {
        let issue=app.issueList[index]
        _=app.textView(app.logText,clickedOnLink:"issue:\(index)",at:0)
        t.check(app.current == main && app.editor.selectedRange().length>0 && issue.line>0,"Clicking the diagnostic selects the source line")
    } else {t.fail("Missing-input failure did not provide a navigable diagnostic")}
    let outside=t.folder.appendingPathComponent("outside.tex");try "outside".write(to:outside,atomically:true,encoding:.utf8)
    t.check(app.diagnosticSource(BuildIssue(file:outside.path,line:1,message:"fake")) == nil && !app.textView(app.logText,clickedOnLink:"issue:-1",at:0),"Diagnostic links reject outside-project paths and invalid indices")

    let recovered=try build(good)
    t.check(recovered.success && app.lastGoodPDF != prior && app.agentState()["pdf_current"] as? Bool == true,"Fixing the source recovers compilation and the current PDF")
    t.check(strip.isHidden,"A successful build takes the strip away")
    // A package that doesn't exist: the Install bar explains it, so the strip stays out of the way.
    let unknownPackage=try build("\\documentclass{article}\n\\usepackage{nonexistentbiviopkg}\n\\begin{document}\nx\n\\end{document}\n")
    t.check(!unknownPackage.success && !app.missingPackages.isEmpty && !app.installBar.isHidden && strip.isHidden && app.logBox.isHidden,"When packages are missing, the Install bar shows, and neither the strip nor the build log does")
    // Stopped: the strip says nothing about a build that didn't finish.
    _=try build("\\documentclass{article}\n\\begin{document}\n\\notARealBivioCommand\n\\end{document}\n")
    t.check(!strip.isHidden,"A failure after the Install bar brings the strip back")
    app.editor.insertText("\\documentclass{article}\n\\begin{document}\n\\def\\forever{\\forever}\\forever\n\\end{document}\n",replacementRange:NSRange(location:0,length:(app.editor.string as NSString).length))
    app.requestBuild();app.cancelBuild()
    guard waitUntil(60,{!app.isBuilding}),app.lastBuildResult?.cancelled == true else{throw failure("Stopped build did not report being stopped")}
    t.check(strip.isHidden,"A stopped build hides the strip")
    _=try build(good)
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
    t.check(strip.isHidden == false && strip.titleLabel.stringValue == "Unknown command \\unknownBivioCommand","A first build that fails shows the strip too")
    let otherProject=t.folder.appendingPathComponent("Another project")
    try fm.createDirectory(at:otherProject,withIntermediateDirectories:true)
    try good.write(to:otherProject.appendingPathComponent("main.tex"),atomically:true,encoding:.utf8)
    app.openProject(otherProject.appendingPathComponent("main.tex"))
    t.check(strip.isHidden,"Opening another project clears the strip")
    guard waitUntil(60,{!app.isBuilding}) else{throw failure("Other project did not build")}
    capture(app.window,"build-failure-explanation",t)
}

/// Reasons for real compiler failures, TeX Live's output, and messages on their own.
private func checkReasons(_ t:TestReport) {
    t.check(BuildReasons.plain("! ! LaTeX Error: File `a b.tex' not found..") == "File \"a b.tex\" not found","TeX's decorations come off a message")
    // TeX Live reports every error as file:line:; the first is the reason, the others are counted.
    let texLive="""
    ./main.tex:3: Undefined control sequence.
    l.3 $\\mathbb
                {R}$
    ./main.tex:9: Missing $ inserted.
    <inserted text>
                    $
    l.9 snake_
              case
    ./chapters/intro.tex:4: LaTeX Error: Environment align undefined.
    ./main.tex:9: Missing $ inserted.
    """
    let teXLiveReason=BuildResult(success:false,pdf:nil,log:texLive,seconds:0,issues:parseIssues(texLive),failure:.compiler).reason
    t.check(teXLiveReason?.title == "Unknown command \\mathbb" && teXLiveReason?.hint.contains("\\usepackage{amssymb}") == true && teXLiveReason?.file == "main.tex" && teXLiveReason?.line == 3 && teXLiveReason?.moreErrors == 2,"TeX Live: the first error, the command and its package, its place, and how many other places (\(String(describing:teXLiveReason)))")
    for (message,title,hint) in [("LaTeX Error: Environment align undefined.","Unknown environment align","\\usepackage{amsmath}"),("LaTeX Error: Environment lemma undefined.","Unknown environment lemma","\\newtheorem{lemma}"),("LaTeX Error: \\begin{figure} on input line 12 ended by \\end{center}.","\\begin{figure} (line 12) is closed by \\end{center}","\\end{figure}"),("Package fontspec Error: The font \"Bivio Sans\" cannot be found.","The font Bivio Sans isn't installed","Font Book"),("Package babel Error: Unknown option `klingon'.","babel: Unknown option \"klingon\"","babel package"),("Package inputenc Error: Unicode character Ω (U+03A9)","The compiler can't typeset the character Ω","XeLaTeX"),("TeX capacity exceeded, sorry [main memory size=5000000].","TeX ran out of memory","\\newcommand")] {
        let reason=BuildReasons.reason(for:message)
        t.check(reason?.title == title && reason?.hint.contains(hint) == true,"\(message) → \(reason?.title ?? "no reason")")
    }
    let stopped=BuildResult(success:false,pdf:nil,log:"",seconds:0,issues:[],cancelled:true)
    let built=BuildResult(success:true,pdf:nil,log:"",seconds:0,issues:[])
    t.check(stopped.reason == nil && built.reason == nil,"A stopped or successful build has no failure reason")
    // Real failures from the bundled compiler: the reason a person sees, and where.
    let compiler=bundledCompiler(),root=t.folder.appendingPathComponent("Reasons")
    try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let cases:[(String,String,String,String,Int)]=[
        ("open","","\\begin{itemize}\n\\item one","\\begin{itemize} (line 3) is never closed",5),
        ("mathbb","","$\\mathbb{R}$","Unknown command \\mathbb",3),
        ("align","","\\begin{align}x\\end{align}","Unknown environment align",3),
        ("ampersand","","Tom & Jerry","An & outside a table",3),
        ("unit","","\\vspace{2}","A length is missing its unit",3),
        ("brace","","text}","There's an extra }",3),
        ("image","\\usepackage{graphicx}\n","\\includegraphics{nofigure.png}","Can't find the image file nofigure.png",4),
        ("columns","","\\begin{tabular}{ll}\na & b & c \\\\\n\\end{tabular}","A table row has too many columns",4),
        ("superscript","","$x^2^3$","Two ^ in a row",3),
        ("preamble","","\\usepackage{amsmath}","\\usepackage only works before \\begin{document}",3),
        ("lonely","","\\item x","\\item outside a list",3),
        ("underscore","","snake_case","Underscore _ outside math mode",3),
        ("unclosed","","\\textbf{Never closed","\\textbf{…} is never closed",0),
    ]
    for (name,preamble,body,title,line) in cases {
        let main=root.appendingPathComponent("\(name).tex")
        try? "\\documentclass{article}\n\(preamble)\\begin{document}\n\(body)\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
        let reason=compiler.build(main:main,output:root.appendingPathComponent("out-\(name)")).reason
        t.check(reason?.title == title && reason?.line == line && reason?.hint.isEmpty == false,"Real \(name) failure reads \"\(title)\" at line \(line) (got \(reason?.title ?? "none") at \(reason?.line ?? -1))")
    }
    let unfinished=root.appendingPathComponent("unfinished.tex")
    try? "\\documentclass{article}\n\\begin{document}\nx\n".write(to:unfinished,atomically:true,encoding:.utf8)
    t.check(compiler.build(main:unfinished,output:root.appendingPathComponent("out-unfinished")).reason?.title == "The document never reaches \\end{document}","A document without \\end{document} says so")
}

/// The strip's color setting: kept as hex, applied at once, text readable on light and dark colors.
private func checkStripColor(_ app:AppController,_ strip:BuildFailureStrip,_ t:TestReport) {
    let key=AppController.failureStripColorKey
    func shown()->String? {strip.layer?.backgroundColor.flatMap{NSColor(cgColor:$0)}.flatMap(AppController.hex)}
    t.check(app.prefs.object(forKey:key) == nil && shown() == "#000000" && strip.titleLabel.textColor == .white,"The strip is black with white text by default")
    t.check(AppController.hex(AppController.color(hex:"#1E88E5")!) == "#1E88E5" && AppController.color(hex:"#12345") == nil && AppController.color(hex:"zzzzzz") == nil,"Colors are kept as #RRGGBB, and anything else is refused")
    app.showSettings()
    guard let well=app.failureStripWell else{t.fail("Settings has no failure strip color");return}
    well.color=AppController.color(hex:"#FFD60A")!;app.failureStripColorChosen(well)
    t.check(app.prefs.string(forKey:key) == "#FFD60A" && shown() == "#FFD60A" && strip.titleLabel.textColor == .black && strip.icon.contentTintColor == .black,"A color chosen in Settings applies at once, and a light one gets black text")
    capture(app.window,"failure-strip-yellow",t)
    well.color=AppController.color(hex:"#B71C1C")!;app.failureStripColorChosen(well)
    t.check(shown() == "#B71C1C" && strip.titleLabel.textColor == .white,"A dark color gets white text")
    app.resetFailureStripColor()
    t.check(app.prefs.object(forKey:key) == nil && shown() == "#000000" && AppController.hex(well.color) == "#000000" && strip.titleLabel.textColor == .white,"Use Black returns the strip and the setting to black")
    app.prefs.set("not a color",forKey:key)
    t.check(AppController.hex(app.failureStripColor) == "#000000","A damaged setting falls back to black")
    app.prefs.removeObject(forKey:key)
    app.settingsWindow?.close()
}

private func failure(_ message:String)->NSError {NSError(domain:"BuildFailureTests",code:1,userInfo:[NSLocalizedDescriptionKey:message])}
