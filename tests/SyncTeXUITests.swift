import AppKit
import PDFKit

/// Covers Sources/SyncTeX.swift and the editor's clicks (Sources/Editor.swift): real double clicks
/// in the source and triple clicks in the PDF, in the app window.
func runSyncTeXUITests(_ app: AppController, _ t: TestReport) {
    syncUIRunner=SyncUITestRunner(app,t);syncUIRunner?.start()
}
private var syncUIRunner:SyncUITestRunner?

final class SyncUITestRunner {
    let app:AppController
    let t:TestReport
    var root:URL {t.folder}
    var child:URL {root.appendingPathComponent("Click Test Project/chapter.tex")}
    var main:URL {root.appendingPathComponent("Click Test Project/main.tex")}
    init(_ app:AppController,_ t:TestReport){self.app=app;self.t=t}
    func record(_ text:String){t.pass(text)}
    func fail(_ text:String){t.fail(text);t.finish()}
    func wait(_ predicate:@escaping ()->Bool,then:@escaping ()->Void) {
        let deadline=Date().addingTimeInterval(25)
        func poll(){
            if predicate(){then();return}
            if Date()>deadline {self.fail("Timed out: \(self.app.status.stringValue)");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1){poll()}
        };poll()
    }
    func start() {
        do {
            try FileManager.default.createDirectory(at:main.deletingLastPathComponent(),withIntermediateDirectories:true)
            try "\\documentclass{article}\n\\begin{document}\nThe pineapple on page one.\n\\newpage\n\\input{chapter}\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
            try "The pineapple on page two. The second pineapple is the target.\n\nA different paragraph follows here.\n".write(to:child,atomically:true,encoding:.utf8)
            app.auto.state = .on;app.openProject(main)
            wait({!self.app.isBuilding && self.app.pdf.document?.pageCount == 2}){self.clickSource()}
        } catch {fail(error.localizedDescription)}
    }
    func postClick(view:NSView,point:NSPoint,count:Int) {
        let location=view.convert(point,to:nil)
        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            let event=NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:app.window.windowNumber,context:nil,eventNumber:1,clickCount:count,pressure:type == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(event,atStart:false)
        }
    }
    func clickSource() {
        app.selectFile(child)
        app.window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        let range=(app.editor.string as NSString).range(of:"pineapple",options:.backwards)
        app.editor.scrollRangeToVisible(range)
        let layout=app.editor.layoutManager!,container=app.editor.textContainer!
        layout.ensureLayout(for:container)
        let glyphs=layout.glyphRange(forCharacterRange:NSRange(location:range.location+3,length:1),actualCharacterRange:nil)
        let rect=layout.boundingRect(forGlyphRange:glyphs,in:container)
        let origin=app.editor.textContainerOrigin
        postClick(view:app.editor,point:NSPoint(x:rect.midX+origin.x,y:rect.midY+origin.y),count:2)
        wait({self.app.status.stringValue.hasPrefix("PDF • page 2")}){
            guard self.app.pdf.currentSelection?.string == "pineapple" else {self.fail("Source word did not highlight in PDF");return}
            self.record("real source double click highlights the word on page two")
            self.clickPDF()
        }
    }
    func clickPDF() {
        app.selectFile(main)
        let page=app.pdf.document!.page(at:1)!,text=page.string! as NSString
        let selection=page.selection(for:text.range(of:"pineapple",options:.backwards))!
        app.pdf.go(to:selection)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
            let rect=selection.bounds(for:page)
            let point=self.app.pdf.convert(NSPoint(x:rect.midX,y:rect.midY),from:page)
            self.postClick(view:self.app.pdf,point:point,count:3)
            self.wait({self.app.status.stringValue.hasPrefix("Source •") && self.app.current?.standardizedFileURL.path == self.child.standardizedFileURL.path}){
                guard (self.app.editor.string as NSString).substring(with:self.app.editor.selectedRange()) == "pineapple" else {self.fail("Reverse click did not select source word");return}
                guard self.app.editor.selectedRange() == (self.app.editor.string as NSString).range(of:"pineapple",options:.backwards) else {self.fail("Reverse click picked the wrong repeated word on the same line");return}
                guard self.app.fileTable.selectedRow>=0,self.app.sidebarRows[self.app.fileTable.selectedRow].url.path == self.child.path else {self.fail("Sidebar did not follow the mapped source file");return}
                self.record("real PDF triple click opens included source, selects the second repeated word, and updates sidebar")
                self.editWithAutoOff()
            }
        }
    }
    func editWithAutoOff() {
        app.auto.state = .off
        app.editor.insertText("mango",replacementRange:app.editor.selectedRange())
        app.navigateToPDF(index:(app.editor.string as NSString).range(of:"mango").location)
        wait({!self.app.isBuilding && self.app.status.stringValue.hasPrefix("PDF •") && self.app.pdf.currentSelection?.string == "mango"}){
            self.record("source jump saves and rebuilds edits with Auto off before navigating")
            self.app.auto.state = .on
            self.t.finish()
        }
    }
}
