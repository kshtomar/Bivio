import AppKit
import PDFKit

/// Covers Sources/FileActions.swift: the Files right-click menu (Open, Rename, Duplicate, Delete,
/// File Info, Set as Main Document), images and PDFs in the sidebar.
func runFileActionTests(_ app: AppController, _ t: TestReport) {
    fileActionRunner=FileActionTestRunner(app,t);fileActionRunner?.start()
}
private var fileActionRunner:FileActionTestRunner?

final class FileActionTestRunner {
    let app:AppController,t:TestReport
    var root:URL {t.folder.appendingPathComponent("project")}
    init(_ app:AppController,_ t:TestReport){self.app=app;self.t=t}
    func record(_ message:String){t.pass(message)}
    func fail(_ message:String){t.fail(message);t.finish()}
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
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            let main=root.appendingPathComponent("main.tex")
            try "\\documentclass{article}\n\\begin{document}\nDraft content for file actions.\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
            try makeImageFixtures()
            app.auto.state = .off;app.openProject(main)
            wait({!self.app.isBuilding && self.app.pdf.document != nil}){self.checkActions()}
        } catch {fail(error.localizedDescription)}
    }
    func makeImageFixtures() throws {
        let assets=root.appendingPathComponent("figures")
        try FileManager.default.createDirectory(at:assets,withIntermediateDirectories:true)
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:32,pixelsHigh:24,bitsPerSample:8,samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        for y in 0..<24 {for x in 0..<32 {bitmap.setColor(NSColor(red:CGFloat(x)/32,green:0.4,blue:CGFloat(y)/24,alpha:1),atX:x,y:y)}}
        try bitmap.representation(using:.png,properties:[:])!.write(to:assets.appendingPathComponent("plot.PNG"))
        let jpeg=bitmap.representation(using:.jpeg,properties:[:])!
        try jpeg.write(to:assets.appendingPathComponent("photo.jpg"));try jpeg.write(to:assets.appendingPathComponent("photo.jpeg"))
        try FileManager.default.createDirectory(at:root.appendingPathComponent("not-an-image.png"),withIntermediateDirectories:true)
        try bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(".hidden.png"))
    }
    func checkImages() throws {
        let expected=["figures/plot.PNG","figures/photo.jpg","figures/photo.jpeg"]
        try require(expected.allSatisfy{name in app.files.contains{app.relative($0) == name}},"PNG/JPG/JPEG not listed at project open")
        try require(!app.files.contains{$0.lastPathComponent == "not-an-image.png" || $0.lastPathComponent == ".hidden.png"},"Image-named directory or hidden file listed")
        let added=root.appendingPathComponent("added.jpeg")
        try FileManager.default.copyItem(at:root.appendingPathComponent("figures/photo.jpeg"),to:added)
        // The change check runs in the background (WorkQueues.files); wait for it to report.
        app.pollFiles()
        _=waitUntil(10,{!app.pollInFlight && app.files.contains{$0.path == added.path}})
        try require(app.files.contains{$0.path == added.path},"Externally added image not detected")
        record("PNG, JPG and JPEG appear, including nested folders and uppercase extensions; new images refresh automatically")
        let current=app.current,source=app.editor.string
        app.selectFile(added)
        try require(app.current == current && app.editor.string == source,"Image selection loaded binary data into source editor")
        let row=app.sidebarRow(for:added)!
        let menu=app.fileContextMenu(for:row)!
        try require(menu.items.contains{$0.title == "Rename…"} && menu.items.contains{$0.title == "File Info…"},"Image context actions missing")
        let original=try Data(contentsOf:added)
        let renamed=try app.renameProjectFile(added,to:"renamed image.jpeg")
        try require(try Data(contentsOf:renamed) == original,"Image rename changed bytes")
        try require(try app.fileInfoText(renamed).contains("bytes"),"Image file metadata unavailable")
        record("image click preserves source; image rename, context menu and File Info work")
    }
    func checkActions() {
        do {
            try checkImages()
            let main=app.main!
            app.writeExport();let pdf=app.exportedPDF!
            let current=app.current,source=app.editor.string
            let row=app.sidebarRow(for:pdf)!
            let menu=app.fileContextMenu(for:row)!
            try require(menu.items.contains{$0.title == "Rename…"} && menu.items.contains{$0.title == "File Info…"},"PDF menu missing requested actions")
            // The file's own actions come first (New File/Folder and the File menu items follow).
            let fileActions=menu.items.prefix{$0.title != "New File"}.filter{!$0.isSeparatorItem}
            try require(!fileActions.isEmpty && fileActions.allSatisfy{($0.representedObject as? URL)?.path == pdf.path},"Menu targeted selected source instead of clicked PDF")
            try require(app.current == current && app.editor.string == source,"Context menu disturbed active source")
            record("right-click menu targets the clicked PDF while source remains unchanged")
            let document=PDFDocument(url:pdf)!
            document.documentAttributes=[PDFDocumentAttribute.titleAttribute:"Metadata fixture",PDFDocumentAttribute.authorAttribute:"Test Author"]
            try require(document.write(to:pdf),"Could not create PDF metadata fixture")
            let info=try app.fileInfoText(pdf)
            try require(info.contains("Pages: 1") && info.contains("Author: Test Author") && info.contains("Title: Metadata fixture") && info.contains("bytes") && info.contains("Modified:"),"PDF metadata missing")
            record("PDF File Info reads page count, author, title, size and dates")
            let renamed=try app.renameProjectFile(pdf,to:"Renamed PDF")
            try require(renamed.lastPathComponent == "Renamed PDF.pdf" && app.files.contains{$0.path == renamed.path} && !FileManager.default.fileExists(atPath:pdf.path),"PDF rename failed")
            try require(app.exportedPDF?.path == renamed.path && app.current == current && app.editor.string == source,"PDF rename disrupted source or export tracking")
            record("PDF rename preserves extension, refreshes sidebar and updates exported-file tracking")
            let copy=try app.duplicateProjectFile(renamed),second=try app.duplicateProjectFile(renamed)
            try require(copy.path != second.path && (try Data(contentsOf:copy)) == (try Data(contentsOf:renamed)),"Duplicate failed or overwritten")
            do {try app.renameProjectFile(copy,to:renamed.lastPathComponent);throw NSError(domain:"Test",code:1,userInfo:[NSLocalizedDescriptionKey:"Rename overwrote an existing file"])} catch ProjectFileError.alreadyExists {}
            do {try app.renameProjectFile(copy,to:"../escape.pdf");throw NSError(domain:"Test",code:1,userInfo:[NSLocalizedDescriptionKey:"Invalid path accepted"])} catch ProjectFileError.invalidName {}
            record("Duplicate preserves bytes with unique names; conflicting names and path escapes are rejected")
            // Delete: in the menu, moves to the Trash, leaves the open source alone.
            try require(app.fileContextMenu(for:app.sidebarRow(for:second)!)!.items.contains{$0.title == "Delete"},"Delete missing from right-click menu")
            app.selectFile(second)
            try require(app.viewingFile?.path == second.path,"PDF not shown before delete")
            let trashedPDF=try app.deleteProjectFile(second)
            try require(!FileManager.default.fileExists(atPath:second.path) && trashedPDF.map{FileManager.default.fileExists(atPath:$0.path)} == true,"PDF was not moved to the Trash")
            try require(!app.files.contains{$0.path == second.path} && app.viewingFile == nil && app.current == current && app.editor.string == source,"Deleting a PDF disturbed the sidebar, preview or source")
            // Deleting the open (non-main) .tex discards its edits and returns to the main document.
            let chapter=root.appendingPathComponent("chapter.tex")
            try "Chapter text.\n".write(to:chapter,atomically:true,encoding:.utf8)
            app.refreshFiles();app.selectFile(chapter);app.editor.insertText("unsaved ",replacementRange:NSRange(location:0,length:0))
            let trashedTex=try app.deleteProjectFile(chapter)
            try require(!FileManager.default.fileExists(atPath:chapter.path) && app.current?.path == main.path && !app.dirty && app.main?.path == main.path,"Deleting the open file did not return to the main document")
            for url in [trashedPDF,trashedTex].compactMap({$0}) {try? FileManager.default.removeItem(at:url)}   // test files only
            record("Delete is in the right-click menu, moves files to the Trash, clears a shown PDF, and leaves the open source or returns to the main document")
            let textInfo=try app.fileInfoText(main)
            try require(textInfo.contains("main.tex") && textInfo.contains("Location:") && !textInfo.contains("PDF properties"),"Text-file metadata incorrect")
            app.editor.insertText("Saved before rename",replacementRange:(app.editor.string as NSString).range(of:"Draft content"))
            let newMain=try app.renameProjectFile(main,to:"Renamed Main.tex")
            try require(app.current?.path == newMain.path && app.main?.path == newMain.path && !app.dirty,"Source/main rename tracking failed")
            try require(try String(contentsOf:newMain,encoding:.utf8).contains("Saved before rename"),"Rename lost pending edits")
            wait({!self.app.isBuilding && self.app.lastBuildResult?.success == true}){
                self.app.exportPDF()
                guard self.app.exportedPDF?.lastPathComponent == "Renamed Main.pdf",self.app.pdf.document?.string?.contains("Saved before rename") == true else {self.fail("Renamed main did not compile/export correctly");return}
                self.record("main-source rename saves pending edits, preserves main-document setting, recompiles and exports with new stem")
                self.t.finish()
            }
        } catch {fail(error.localizedDescription)}
    }
}
