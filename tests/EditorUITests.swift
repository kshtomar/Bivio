import AppKit
import PDFKit

/// Covers Sources/App.swift and Sources/Editor.swift end to end in the window: open a project,
/// autosave and auto-compile, errors and their links, recovery, external edits, Export PDF, and
/// showing a project PDF in the preview pane. The main file has a space in its name.
func runEditorUITests(_ app: AppController, _ t: TestReport) {
    editorRunner=UITestRunner(app,t);editorRunner?.start()
}
private var editorRunner:UITestRunner?

final class UITestRunner {
    let app:AppController
    let t:TestReport
    var root:URL {t.folder}
    init(_ app:AppController,_ t:TestReport){self.app=app;self.t=t}
    func waitFor(_ test:@escaping ()->Bool,timeout:Double=20,then:@escaping ()->Void) {
        let deadline=Date().addingTimeInterval(timeout)
        func poll(){
            if test(){then();return}
            if Date()>deadline{self.fail("Timed out waiting for UI state");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1){poll()}
        }
        poll()
    }
    func record(_ message:String){t.pass(message)}
    func fail(_ message:String){t.fail(message);t.finish()}
    func start(){
        do {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            let project=root.appendingPathComponent("UI Test Project")
            try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
            let fixture=try String(contentsOf:Bundle.main.resourceURL!.appendingPathComponent("Examples/Welcome/main.tex"),encoding:.utf8)
            let name="Report Draft.tex"
            try fixture.write(to:project.appendingPathComponent(name),atomically:true,encoding:.utf8)
            app.auto.state = .on
            app.openProject(project)
            waitFor({!self.app.isBuilding && self.app.pdf.document != nil}){self.editAndSave()}
        }catch{fail(error.localizedDescription)}
    }
    func editAndSave(){
        record("native app opens a local project and displays compiled PDF")
        let ns=app.editor.string as NSString;let range=ns.range(of:"Your next idea")
        app.editor.insertText("Autosave confirmed",replacementRange:range)
        // The save (and auto-compile) is scheduled Tuning.Editing.autosaveDelay after the keystroke.
        let wait=app.saveTimer.map{$0.fireDate.timeIntervalSinceNow} ?? -1
        let delay=Tuning.Editing.autosaveDelay
        if !(wait > delay-0.15 && wait <= delay+0.01) {fail("A keystroke should schedule the save \(delay) s later (scheduled in \(wait) s)");return}
        waitFor({!self.app.dirty && !self.app.isBuilding && self.app.pdf.document?.string?.contains("Autosave confirmed") == true}){
            guard let disk=try? String(contentsOf:self.app.main!,encoding:.utf8),disk.contains("Autosave confirmed") else{self.fail("Edit was not saved to disk");return}
            self.record("editor input auto-saves and auto-compiles into the PDF")
            self.checkError()
        }
    }
    func checkError(){
        let previous=app.lastGoodPDF
        app.editor.insertText("\n\\undefinedBivioCommand\n",replacementRange:NSRange(location:0,length:0))
        waitFor({!self.app.dirty && !self.app.isBuilding && self.app.lastBuildResult?.success == false}){
            guard self.app.lastGoodPDF == previous,self.app.pdf.document?.string?.contains("Autosave confirmed") == true,!self.app.issueList.isEmpty,
                  self.app.failureStrip?.isHidden == false,self.app.failureStrip?.titleLabel.stringValue == "Unknown command \\undefinedBivioCommand" else{
                self.fail("Error did not preserve PDF or show why in the failure strip (\(self.app.failureStrip?.titleLabel.stringValue ?? "no strip"))");return
            }
            self.record("invalid source shows why in the failure strip and preserves last successful PDF")
            let issue=self.app.issueList[0]
            _ = self.app.textView(self.app.logText,clickedOnLink:"issue:0",at:0)
            let selected=(self.app.editor.string as NSString).substring(with:self.app.editor.selectedRange())
            guard selected.contains("undefinedBivioCommand"),issue.line>0 else{self.fail("Error link did not navigate to source");return}
            self.record("clickable error navigates to the offending source line")
            let r=(self.app.editor.string as NSString).range(of:"\n\\undefinedBivioCommand\n")
            self.app.editor.insertText("",replacementRange:r)
            self.waitFor({!self.app.dirty && !self.app.isBuilding && self.app.lastBuildResult?.success == true}){self.externalChange()}
        }
    }
    func externalChange(){
        record("fixing LaTeX recovers the live PDF preview")
        do {
            let disk=try String(contentsOf:app.main!,encoding:.utf8)
            try disk.replacingOccurrences(of:"Autosave confirmed",with:"External change confirmed").write(to:app.main!,atomically:true,encoding:.utf8)
            waitFor({!self.app.isBuilding && self.app.pdf.document?.string?.contains("External change confirmed") == true}){
                guard self.app.editor.string.contains("External change confirmed") else{self.fail("External edit not reflected in editor");return}
                self.record("external source changes reload in editor and automatically refresh PDF")
                self.finish()
            }
        }catch{fail(error.localizedDescription)}
    }
    func finish(){
        guard !app.outline.isEmpty else{fail("Document outline is empty");return}
        let export=app.main!.deletingPathExtension().appendingPathExtension("pdf")
        _ = NSApp.sendAction(app.exportMenuItem.action!,to:app.exportMenuItem.target,from:app.exportMenuItem)
        guard app.exportedPDF == export,
            PDFDocument(url:export)?.string?.contains("External change confirmed") == true else {fail("Export menu item did not save the PDF beside the main TeX file");return}
        record("actual Export PDF menu item saves beside main.tex; exported PDF reopens with expected text")
        app.auto.state = .off
        let range=(app.editor.string as NSString).range(of:"External change confirmed")
        app.editor.insertText("Latest export confirmed",replacementRange:range)
        _ = NSApp.sendAction(app.exportMenuItem.action!,to:app.exportMenuItem.target,from:app.exportMenuItem)
        waitFor({!self.app.isBuilding && PDFDocument(url:export)?.string?.contains("Latest export confirmed") == true}){
            self.record("Export menu item builds unsaved edits with Auto off and replaces the PDF in the project folder")
            self.app.auto.state = .on
            self.verifyPDFSidebar(export)
        }
    }
    func verifyPDFSidebar(_ export:URL) {
        guard app.files.filter({$0.path == export.path}).count == 1 else {fail("Exported PDF missing or duplicated in Files sidebar");return}
        guard app.main?.pathExtension.lowercased() == "tex",!app.files.contains(where:{$0.path.contains("/.bivio/")}) else {fail("Main document became a PDF or internal builds entered sidebar");return}
        record("same-stem PDF appears immediately once in Files, excluding internal builds")
        let source=app.editor.string,active=app.current
        app.selectFile(export)
        guard app.editor.string == source,app.current == active else {fail("Opening PDF changed the source editor");return}
        guard app.viewingFile == export,!app.viewingBar.isHidden,app.pdf.document?.documentURL == export else {fail("Clicked PDF was not shown in the preview pane");return}
        app.backToDocumentPDF()
        guard app.viewingFile == nil,app.viewingBar.isHidden,app.pdf.document?.documentURL == app.lastGoodPDF else {fail("Back to Document PDF did not restore the compiled PDF");return}
        record("clicking exported PDF shows it in the preview pane, in the same window, without loading binary PDF as source; Back restores the compiled PDF")
        let main=app.main!
        app.openProject(main)
        waitFor({!self.app.isBuilding && self.app.pdf.document != nil}) {
            guard self.app.files.contains(where:{$0.path == export.path}),self.app.editor.string == source else {self.fail("PDF or source missing after reopening project");return}
            self.record("exported PDF remains in Files after reopening project; source unchanged")
            self.t.finish()
        }
    }

}
