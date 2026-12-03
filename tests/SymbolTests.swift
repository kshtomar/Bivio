import AppKit

struct HeldOutSymbol:Decodable {let symbol:Int,strokes:[[InkPoint]]}
func symbolTestFixtures()throws->[HeldOutSymbol] {
    let path=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Symbols/held-out.json")
    return try JSONDecoder().decode([HeldOutSymbol].self,from:Data(contentsOf:path))
}
func runSymbolLibraryTests(_ t:TestReport)throws {
    let library=try SymbolLibrary(folder:Bundle.main.resourceURL!.appendingPathComponent("Symbols"))
    try require(library.symbols.count>=1000 && library.templates.count>=40000,"Symbol library or handwriting examples incomplete")
    try require(library.symbols.filter{$0.preview != nil}.count>=1000,"Symbol previews missing")
    let alpha=library.symbols.first{$0.command == "\\alpha" && $0.package == "latex2e"}!
    let check=library.symbols.first{$0.command == "\\checkmark" && $0.package == "amssymb"}!
    try require(alpha.math && !alpha.text && alpha.imports.isEmpty,"Built-in alpha metadata incorrect")
    try require(check.imports == ["\\usepackage{amssymb}"] && check.math && check.text,"Package/mode metadata incorrect")
    t.pass("complete local catalog, handwriting examples, rendered previews and required package/mode metadata")
    let original=[[InkPoint(x:10,y:20),InkPoint(x:30,y:40),InkPoint(x:60,y:25)]]
    let transformed=original.map{$0.map{InkPoint(x:$0.x*3+200,y:$0.y*3-100)}}
    let a=SymbolLibrary.preprocess(original).flatMap{$0},b=SymbolLibrary.preprocess(transformed).flatMap{$0}
    try require(a.count == b.count && zip(a,b).allSatisfy{abs($0.x-$1.x)<1e-10 && abs($0.y-$1.y)<1e-10},"Drawing normalization depends on translation/scale")
    try require(SymbolLibrary.preprocess([[InkPoint(x:5,y:5),InkPoint(x:5,y:5)]]) == [[InkPoint(x:0.5,y:0.5)]],"Dots/duplicate points are not handled")
    try require(library.recognize([]).isEmpty,"Empty drawing returned arbitrary recognition matches")
    let cancel=SymbolRecognitionTask();cancel.cancel();try require(library.recognize(original,task:cancel).isEmpty,"Cancelled recognition was not discarded")
    t.pass("drawing normalization preserves translation/scale; empty, duplicate and cancelled strokes are safe")
    let held=try symbolTestFixtures(),subset=stride(from:0,to:held.count,by:max(1,held.count/80)).map{held[$0]}
    var top1=0,top5=0,top10=0;let start=Date()
    for sample in subset {
        let results=library.recognizeProcessed(sample.strokes.flatMap{$0},limit:10)
        let expected=library.symbols[sample.symbol].command
        let rank=results.firstIndex{library.symbols[$0.index].command == expected}
        if let rank=rank {if rank == 0 {top1 += 1};if rank<5 {top5 += 1};top10 += 1}
    }
    t.note("Held-out preprocessed examples: \(subset.count); command top-1 \(top1), top-5 \(top5), top-10 \(top10); \(String(format:"%.2f",Date().timeIntervalSince(start))) s. These are ranking checks on the upstream processed representation, not a measured accuracy for new raw handwriting.")
    try require(Double(top10)/Double(subset.count)>=0.70,"Handwriting ranking misses too many held-out commands")
    t.pass("held-out handwriting ranks the correct command among close alternatives across a broad symbol sample")
    let search=library.search("infty")
    try require(search.contains{library.symbols[$0.index].command == "\\infty"},"Command search failed")
    try require(library.search("amssymb checkmark").contains{library.symbols[$0.index].id == check.id},"Package search failed")
    for symbol in library.symbols {if let r=symbol.preview {try require(r.count == 4 && r[0]>=0 && r[1]>=0 && r[2]>0 && r[3]>0 && r[0]+r[2]<=1212 && r[1]+r[3]<=1184,"Invalid preview crop")}}
    t.pass("search by command/package and all preview crop bounds are valid")
    try require(AppController.symbolMathContext("text $x + "),"Inline math not detected")
    try require(AppController.symbolMathContext("\\begin{align*}\nx &= "),"Math environment not detected")
    try require(AppController.symbolMathContext("\\[x + "),"Display math not detected")
    try require(!AppController.symbolMathContext("Price \\$5. % $ignored\nText"),"Escaped dollars/comments treated as math")
    try require(!AppController.symbolMathContext("$x$ finished"),"Closed math treated as open")
    t.pass("automatic insertion distinguishes ordinary text, inline/display math, math environments and comments")
}

func runSymbolsUITests(_ app:AppController,_ t:TestReport) {
    do {
        let project=t.folder.appendingPathComponent("project")
        try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
        let source="\\documentclass{article}\n\\begin{document}\nBefore TARGET after.\nInline $x + SLOT$.\n\\end{document}\n"
        try source.write(to:project.appendingPathComponent("main.tex"),atomically:true,encoding:.utf8)
        app.auto.state = .off;app.openProject(project)
        guard waitUntil(30,{!app.isBuilding && app.pdf.document != nil}) else{t.fail("Fixture did not compile");t.finish()}
        app.editor.setSelectedRange((app.editor.string as NSString).range(of:"TARGET"))
        let windows=NSApp.windows.filter{$0.isVisible}.count
        app.symbolsTab.performClick(nil)
        guard let browser=app.symbolsBrowser else{t.fail("Symbols tab did not open");t.finish()}
        app.window.contentView?.layoutSubtreeIfNeeded()
        t.check(app.symbolsShown && !app.packagesShown && app.symbolsTab.isSelected && !app.filesTab.isSelected,"Symbols is a distinct selected left activity tab")
        t.check(browser.view.window === app.window && NSApp.windows.filter{$0.isVisible}.count == windows,"Symbols opens in the same window")
        let width=browser.canvas.bounds.width,height=browser.canvas.bounds.height
        let points=(0...100).map{n -> NSPoint in let angle=Double(n)*2*Double.pi/100;return NSPoint(x:width*(0.5+0.40*sin(angle)),y:height*(0.5+0.20*sin(2*angle)))}
        func event(_ type:NSEvent.EventType,_ point:NSPoint)->NSEvent {NSEvent.mouseEvent(with:type,location:browser.canvas.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:app.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!}
        browser.canvas.mouseDown(with:event(.leftMouseDown,points[0]))
        for point in points.dropFirst(){browser.canvas.mouseDragged(with:event(.leftMouseDragged,point))}
        browser.canvas.mouseUp(with:event(.leftMouseUp,points.last!))
        t.check(waitUntil(20,{browser.countLabel.stringValue.contains("closest")}),"Real drawing mouse events produce ranked matches")
        let infinity=browser.matches.firstIndex{browser.library.symbols[$0.index].command == "\\infty"}
        t.note("Hand-drawn infinity rank: \(infinity.map{String($0+1)} ?? "not in matches")")
        t.check(infinity.map{$0<10} ?? false,"A hand-drawn infinity is recognized among the ten closest commands")
        if let row=infinity {browser.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)}
        capture(app.window,"symbols-infinity",t)
        browser.insertButton.performClick(nil)
        t.check(!app.symbolsShown && app.editor.string.contains("Before \\(\\infty\\) after."),"Insert replaces the original source selection and adds inline math delimiters in ordinary text")
        app.editor.undoManager?.undo()
        t.check(app.editor.string == source,"Symbol insertion is undoable")
        app.editor.setSelectedRange((app.editor.string as NSString).range(of:"SLOT"));app.showSymbolsTab()
        browser.search.stringValue="\\alpha";browser.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:browser.search))
        guard let row=browser.matches.firstIndex(where:{browser.library.symbols[$0.index].command == "\\alpha" && browser.library.symbols[$0.index].package == "latex2e"}) else{t.fail("Search did not find alpha");t.finish()}
        browser.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);browser.insertButton.performClick(nil)
        t.check(app.editor.string.contains("Inline $x + \\alpha$."),"Insert inside existing math uses the command without extra math delimiters")
        app.showSymbolsTab();let before=app.editor.string
        app.editor.insertText("% changed while drawing\n",replacementRange:NSRange(location:0,length:0))
        browser.insertButton.performClick(nil)
        t.check(app.editor.string == "% changed while drawing\n"+before && !browser.message.isHidden,"A stale insertion anchor preserves new edits and asks for a new source position")
        app.showPackagesTab();t.check(app.packagesShown && !app.symbolsShown && app.packagesTab.isSelected,"Packages replaces Symbols in the same window")
        app.showSymbolsTab();t.check(app.symbolsShown && !app.packagesShown,"Symbols replaces Packages")
        for (size,log) in [(NSSize(width:1440,height:900),false),(NSSize(width:1000,height:680),false),(NSSize(width:1000,height:680),true)] {
            app.window.setContentSize(size);app.setLogVisible(log);app.window.contentView?.layoutSubtreeIfNeeded()
            let area=windowRect(browser.view),canvas=windowRect(browser.canvas),insert=windowRect(browser.insertButton),table=windowRect(browser.table.enclosingScrollView!)
            t.note("canvas \(canvas); drawing pane \(windowRect(browser.canvas.superview!))")
            t.check(windowRect(browser.canvas.superview!).contains(canvas) && area.contains(canvas) && canvas.width>=160 && abs(canvas.width-canvas.height)<1,"Drawing canvas fits at \(Int(size.width))×\(Int(size.height)), log \(log)")
            t.check(area.contains(insert) && table.height>=80,"Results and Insert button remain usable at \(Int(size.width))×\(Int(size.height)), log \(log)")
            capture(app.window,"symbols-\(Int(size.width))-log-\(log)",t)
        }
        app.setLogVisible(false);app.window.setContentSize(NSSize(width:1440,height:900))
        app.window.appearance=NSAppearance(named:.darkAqua);app.window.contentView?.layoutSubtreeIfNeeded();capture(app.window,"symbols-dark",t)
        app.window.appearance=NSAppearance(named:.aqua);app.window.contentView?.layoutSubtreeIfNeeded();capture(app.window,"symbols-light",t)
        app.showEditorTab();t.check(!app.symbolsShown && !app.packagesShown && app.filesTab.isSelected,"Editor restores the original panes")
        t.check(app.saveCurrent(),"Source edits from symbol insertion save normally")
        app.requestBuild()
        t.check(waitUntil(30,{!app.isBuilding}) && app.lastBuildResult?.success == true,"The document produced by symbol insertion compiles successfully")
        if CommandLine.arguments.contains("--keep-symbols-open") {
            app.showSymbolsTab();browser.search.stringValue="";browser.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:browser.search))
            browser.canvas.setStrokes([points.map{InkPoint(x:Double($0.x/width),y:Double($0.y/height))}])
            _ = waitUntil(10,{browser.countLabel.stringValue.contains("closest")})
            app.window.title="Symbols Review — LaTeX Workbench"
            capture(app.window,"symbols-final-review",t)
            return
        }
    } catch {t.fail(error.localizedDescription)}
    t.finish()
}
