import AppKit
import PDFKit
import os

struct SyncRecord {
    let values:[String:String]
    func number(_ key:String)->CGFloat {CGFloat(Double(values[key] ?? "") ?? 0)}
    var page:Int {Int(values["Page"] ?? "") ?? 0}
    var line:Int {Int(values["Line"] ?? "") ?? 0}
    var column:Int {Int(values["Column"] ?? "") ?? 0}
    var input:String {values["Input"] ?? ""}
    // SyncTeX measures down from the media box's top-left; PDFKit measures up.
    func rectangle(on page:PDFPage)->NSRect {
        let media=page.bounds(for:.mediaBox)
        return NSRect(x:media.minX+number("h"),y:media.maxY-number("v"),width:max(2,number("W")),height:max(10,number("H")))
    }
}
struct SyncTeX {
    let binary:URL
    /// Runs the helper sandboxed: it parses .synctex files a build wrote, which a document or
    /// package can shape, so it may only read the source folder and the PDF's folder, and write,
    /// run or connect to nothing.
    func query(_ arguments:[String],workingDirectory:URL,pdf:URL)->[SyncRecord] {
        guard Sandbox.isAvailable else{return []}
        let interval=signposts.beginInterval("SyncTeX lookup",id:signposts.makeSignpostID())
        defer {signposts.endInterval("SyncTeX lookup",interval)}
        var sandbox=Sandbox();sandbox.readable=[workingDirectory,pdf.deletingLastPathComponent()];sandbox.executables=[binary]
        // The watchdog below needs Bivio running; the processor-time limit doesn't.
        sandbox.cpuSeconds=Tuning.Compile.syncTeXProcessorSeconds
        let (tool,wrapped)=sandbox.wrap(binary,arguments)
        let process=Process();process.executableURL=tool;process.arguments=wrapped
        process.currentDirectoryURL=workingDirectory
        // Never honor external viewer/editor commands from the shell environment.
        process.environment=Sandbox.cleanEnvironment(ProcessInfo.processInfo.environment)
        let output=Pipe();process.standardOutput=output;process.standardError=FileHandle.nullDevice
        do {
            try process.run()
            let watchdog=DispatchWorkItem {if process.isRunning {process.terminate()}}
            DispatchQueue.global().asyncAfter(deadline:.now()+Tuning.Compile.syncTeXTimeout,execute:watchdog)
            let data=output.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit();watchdog.cancel()
            if CommandLine.arguments.contains("--sync-ui-test") {
                let trace=arguments.joined(separator:"\n")+"\n---\n"+(String(data:data,encoding:.utf8) ?? "")
                try? trace.write(to:workingDirectory.appendingPathComponent(".bivio/sync-query-\(UUID().uuidString).txt"),atomically:true,encoding:.utf8)
            }
            guard process.terminationStatus == 0,let text=String(data:data,encoding:.utf8) else{return []}
            var records:[SyncRecord]=[];var values:[String:String]=[:]
            for line in text.components(separatedBy:.newlines) {
                if line == "SyncTeX result begin" {values=[:]}
                else if line == "SyncTeX result end" {if !values.isEmpty {records.append(SyncRecord(values:values))}}
                else if let colon=line.firstIndex(of:":") {
                    let key=String(line[..<colon])
                    if key == "Output",values["Output"] != nil {records.append(SyncRecord(values:values));values=[:]}
                    values[key]=String(line[line.index(after:colon)...])
                }
            }
            return records
        } catch {return []}
    }
    func forward(file:URL,line:Int,column:Int,pdf:URL,main:URL)->[SyncRecord] {
        let result=query(["view","-i","\(line):\(column):\(file.path)","-o",pdf.path],workingDirectory:main.deletingLastPathComponent(),pdf:pdf)
        if !result.isEmpty {return result}
        let resolved=file.resolvingSymlinksInPath()
        guard resolved.path != file.path else{return []}
        return query(["view","-i","\(line):\(column):\(resolved.path)","-o",pdf.path],workingDirectory:main.deletingLastPathComponent(),pdf:pdf)
    }
    func reverse(page:Int,point:NSPoint,pdf:URL,main:URL)->[SyncRecord] {
        query(["edit","-o",String(format:"%d:%.4f:%.4f:%@",locale:Locale(identifier:"en_US_POSIX"),page,Double(point.x),Double(point.y),pdf.path)],workingDirectory:main.deletingLastPathComponent(),pdf:pdf)
    }
}

final class SyncPDFView:PDFView {
    var onNavigateToSource:((PDFPage,NSPoint)->Void)?
    private var mouseMonitor:Any?

    /// Every PDF shown here first has its pages marked as not being forms. On current macOS (seen
    /// on 27.2), PDFKit runs Vision document recognition on each page that becomes visible, to find fillable
    /// form fields. A compiled LaTeX document is never a paper form, and the work is costly: each
    /// request blocks a worker thread while it waits its turn, and auto-compile replaces the PDF
    /// faster than the requests finish. Over a long session they used up the process's 64 worker
    /// threads, and Bivio hung when quitting needed one more (hang report, 2026-12-04).
    override var document:PDFDocument? {
        get {super.document}
        set {
            if let newValue {SyncPDFView.skipFormDetection(newValue)}
            super.document=newValue
        }
    }
    /// Marks each page as already checked and not a form candidate. These page properties aren't
    /// public API, so each is set only where the page answers to it; elsewhere nothing changes.
    static func skipFormDetection(_ document:PDFDocument) {
        let candidate=NSSelectorFromString("setCandidateForFormDetection:"),performed=NSSelectorFromString("setDidPerformFormDetection:")
        for index in 0..<document.pageCount {
            guard let page=document.page(at:index) else{continue}
            if page.responds(to:candidate) {page.setValue(false,forKey:"candidateForFormDetection")}
            if page.responds(to:performed) {page.setValue(true,forKey:"didPerformFormDetection")}
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor);mouseMonitor=nil}
        guard window != nil else{return}
        // PDFKit's internal document view receives mouse events, rather than PDFView.
        mouseMonitor=NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown){[weak self] event in
            guard let self=self,event.window === self.window,event.clickCount >= 3 else{return event}
            let point=self.convert(event.locationInWindow,from:nil)
            if self.bounds.contains(point),let page=self.page(for:point,nearest:false) {
                let pagePoint=self.convert(point,to:page)
                DispatchQueue.main.async {[weak self] in self?.onNavigateToSource?(page,pagePoint)}
            }
            return event
        }
    }
    deinit {if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor)}}
}

extension AppController {
    var synchronizer:SyncTeX {SyncTeX(binary:Bundle.main.resourceURL!.appendingPathComponent("synctex"))}
    @objc func showCursorInPDF() {navigateToPDF(index:editor.selectedRange().location)}
    @objc func showPDFSelectionInSource() {
        guard let selection=pdf.currentSelection,let page=selection.pages.first else {
            status.stringValue="Select PDF text or triple click the PDF to find its source";return
        }
        let rect=selection.bounds(for:page)
        navigateToSource(page:page,point:NSPoint(x:rect.midX,y:rect.midY))
    }
    func navigateToPDF(index:Int) {
        guard let file=current else{return}
        if dirty || lastCompiledRevision != revision || lastGoodPDF == nil || isBuilding {
            pendingForward=(file,index);requestBuild();return
        }
        performForward(file:file,index:index)
    }
    func performForward(file:URL,index:Int,completion:AgentReply?=nil) {
        backToDocumentPDF()
        guard let output=lastGoodPDF,let main=main else{completion?(.failure(AgentError("NO_PDF","Compile a document first")));return}
        let source:String
        if current == file {source=editor.string} else {source=(try? String(contentsOf:file,encoding:.utf8)) ?? ""}
        let ns=source as NSString;let offset=min(index,ns.length)
        let range=ns.lineRange(for:NSRange(location:offset,length:0))
        let line=ns.substring(to:offset).filter{$0 == "\n"}.count+1
        let column=offset-range.location+1
        let word=sourceWord(in:source,at:offset)
        let request=UUID();syncRequest=request;let token=session;let engine=synchronizer
        WorkQueues.syncTeX.async { [weak self] in
            let matches=engine.forward(file:file,line:line,column:column,pdf:output,main:main)
            DispatchQueue.main.async {
                guard let self=self,self.session == token,self.syncRequest == request,self.lastGoodPDF == output,self.lastCompiledRevision == self.revision,!self.dirty else{completion?(.failure(AgentError("DOCUMENT_CHANGED","Navigation was superseded by an edit, project switch or newer request")));return}
                guard let match=matches.first,let page=self.pdf.document?.page(at:match.page-1) else {
                    self.status.stringValue="No typeset location for this source line";completion?(.failure(AgentError("NO_MAPPING","No typeset location for this source line")));return
                }
                // Refine only inside compiler-mapped boxes, never by a global first-word match.
                var selections:[PDFSelection]=[]
                for record in matches where record.page == match.page {
                    let box=record.rectangle(on:page).insetBy(dx:-3,dy:-3)
                    if let pageText=page.string,!word.isEmpty {
                        let text=pageText as NSString
                        var search=NSRange(location:0,length:text.length)
                        while search.length>0 {
                            let found=text.range(of:word,options:[],range:search)
                            if found.location == NSNotFound {break}
                            if self.sourceWord(in:pageText,at:found.location) == word,let selection=page.selection(for:found),box.intersects(selection.bounds(for:page)) {selections.append(selection)}
                            search=NSRange(location:NSMaxRange(found),length:text.length-NSMaxRange(found))
                        }
                    }
                }
                // Keep reading order and remove duplicates from overlapping mapped boxes.
                selections.sort {let a=$0.bounds(for:page),b=$1.bounds(for:page);return abs(a.midY-b.midY)>3 ? a.midY>b.midY : a.minX<b.minX}
                var unique:[PDFSelection]=[]
                for selection in selections where !unique.contains(where:{$0.bounds(for:page) == selection.bounds(for:page)}) {unique.append(selection)}
                let before=ns.substring(with:NSRange(location:range.location,length:offset-range.location))
                let occurrence=word.isEmpty ? 0 : max(0,before.components(separatedBy:word).count-1)
                if let selected=unique.isEmpty ? nil : unique[min(occurrence,unique.count-1)] {
                    selected.color = .systemYellow;self.pdf.setCurrentSelection(selected,animate:true);self.pdf.go(to:selected)
                } else {
                    let box=match.rectangle(on:page)
                    self.pdf.go(to:box.insetBy(dx:-15,dy:-35),on:page)
                    if let selection=page.selection(for:box) {selection.color = .systemYellow;self.pdf.setCurrentSelection(selection,animate:true)}
                }
                self.updatePage();self.status.stringValue="PDF • page \(match.page) ← \(self.relative(file)):\(line)"
                let box=self.pdf.currentSelection?.bounds(for:page) ?? match.rectangle(on:page)
                completion?(.success(["path":self.relative(file),"line":line,"column":column,"page":match.page,"x":box.midX,"y":box.midY,"width":box.width,"height":box.height,"coordinate_system":"PDF points, bottom-left origin"]))
            }
        }
    }
    func navigateToSource(page:PDFPage,point:NSPoint,completion:AgentReply?=nil) {
        guard viewingFile == nil else {completion?(.failure(AgentError("NOT_DOCUMENT_PDF","A project file is shown in the preview; go back to the document PDF first")));return}
        guard let output=lastGoodPDF,let main=main,let document=pdf.document else{completion?(.failure(AgentError("NO_PDF","Compile a document first")));return}
        guard !dirty,lastCompiledRevision == revision,!isBuilding else {
            requestBuild();status.stringValue="Updating PDF — triple click again when compilation finishes";completion?(.failure(AgentError("STALE_PDF","PDF is updating; retry after compilation")));return
        }
        let pageNumber=document.index(for:page)+1;let media=page.bounds(for:.mediaBox)
        let coordinate=NSPoint(x:point.x-media.minX,y:media.maxY-point.y)
        let word=page.selectionForWord(at:point)?.string ?? ""
        let request=UUID();syncRequest=request;let token=session;let engine=synchronizer
        WorkQueues.syncTeX.async { [weak self] in
            let records=engine.reverse(page:pageNumber,point:coordinate,pdf:output,main:main)
            let boxes=records.first.map {record in engine.forward(file:URL(fileURLWithPath:record.input,relativeTo:main.deletingLastPathComponent()),line:record.line,column:0,pdf:output,main:main)} ?? []
            DispatchQueue.main.async {
                guard let self=self,self.session == token,self.syncRequest == request,self.lastGoodPDF == output,self.lastCompiledRevision == self.revision,!self.dirty else{completion?(.failure(AgentError("DOCUMENT_CHANGED","Navigation was superseded by an edit, project switch or newer request")));return}
                guard let match=records.first,match.line>0,!match.input.isEmpty else {
                    self.status.stringValue="No source mapping at this PDF location";completion?(.failure(AgentError("NO_MAPPING","No source mapping at this PDF location")));return
                }
                // Retain the compiler's path spelling: standardizing /private/tmp to /tmp
                // loses the exact input tag stored by SyncTeX.
                var file=match.input.hasPrefix("/") ? URL(fileURLWithPath:match.input) : main.deletingLastPathComponent().appendingPathComponent(match.input)
                if !self.fm.fileExists(atPath:file.path),file.pathExtension.isEmpty {file=file.appendingPathExtension("tex")}
                guard self.fm.fileExists(atPath:file.path) else {self.status.stringValue="Mapped source file is unavailable";completion?(.failure(AgentError("NOT_FOUND","Mapped source file is unavailable")));return}
                if completion != nil {
                    do {_ = try self.agentProjectFile(file.path)}
                    catch {completion?(.failure(error));return}
                }
                self.selectFile(file);guard self.current?.standardizedFileURL.path == file.standardizedFileURL.path else{completion?(.failure(AgentError("OPEN_FAILED","Could not open mapped source file")));return}
                self.goLine(match.line)
                let lineRange=self.editor.selectedRange();let text=self.editor.string as NSString
                let found=word.isEmpty ? NSRange(location:NSNotFound,length:0) : text.range(of:word,options:[],range:lineRange)
                if found.location != NSNotFound {
                    var candidates:[NSRange]=[];var remaining=lineRange
                    while remaining.length>0 {
                        let next=text.range(of:word,options:[],range:remaining)
                        if next.location == NSNotFound {break}
                        if self.sourceWord(in:self.editor.string,at:next.location) == word {candidates.append(next)}
                        remaining=NSRange(location:NSMaxRange(next),length:NSMaxRange(lineRange)-NSMaxRange(next))
                    }
                    // Disambiguate repeated words inside the mapped source line using reading order.
                    let pageText=(page.string ?? "") as NSString
                    var pdfWords:[NSRect]=[];var search=NSRange(location:0,length:pageText.length)
                    while search.length>0 {
                        let next=pageText.range(of:word,options:[],range:search)
                        if next.location == NSNotFound {break}
                        if self.sourceWord(in:pageText as String,at:next.location) == word,let selection=page.selection(for:next) {
                            let rect=selection.bounds(for:page)
                            if boxes.contains(where:{$0.page == pageNumber && $0.rectangle(on:page).insetBy(dx:-3,dy:-3).intersects(rect)}) {pdfWords.append(rect)}
                        }
                        search=NSRange(location:NSMaxRange(next),length:pageText.length-NSMaxRange(next))
                    }
                    pdfWords.sort{abs($0.midY-$1.midY)>3 ? $0.midY>$1.midY : $0.minX<$1.minX}
                    let ordinal=pdfWords.indices.min{a,b in hypot(pdfWords[a].midX-point.x,pdfWords[a].midY-point.y)<hypot(pdfWords[b].midX-point.x,pdfWords[b].midY-point.y)} ?? 0
                    let selected=candidates.isEmpty ? found : candidates[min(ordinal,candidates.count-1)]
                    self.editor.setSelectedRange(selected);self.editor.scrollRangeToVisible(selected)
                }
                else if match.column>0 {
                    self.editor.setSelectedRange(NSRange(location:min(lineRange.location+match.column-1,NSMaxRange(lineRange)),length:0))
                }
                self.status.stringValue="Source • \(self.relative(file)):\(match.line) ← page \(pageNumber)"
                completion?(.success(["path":self.relative(file),"line":match.line,"column":max(0,match.column),"page":pageNumber,"selection":["start_utf16":self.editor.selectedRange().location,"length_utf16":self.editor.selectedRange().length]]))
            }
        }
    }
    func sourceWord(in source:String,at index:Int)->String {
        let ns=source as NSString;guard ns.length>0 else{return ""}
        let allowed=CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"'-"))
        var start=min(index,ns.length-1),end=start
        func isWord(_ i:Int)->Bool {guard let scalar=UnicodeScalar(ns.character(at:i)) else{return false};return allowed.contains(scalar)}
        guard isWord(start) else{return ""}
        while start>0 && isWord(start-1) {start -= 1}
        while end<ns.length && isWord(end) {end += 1}
        return ns.substring(with:NSRange(location:start,length:end-start))
    }
}
