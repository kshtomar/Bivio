import AppKit
import PDFKit
import UniformTypeIdentifiers

let projectImageExtensions:Set<String>=["png","jpg","jpeg"]
func isProjectPreviewFile(_ url:URL)->Bool {url.pathExtension.lowercased() == "pdf" || projectImageExtensions.contains(url.pathExtension.lowercased())}

final class ProjectFileTable:NSTableView {
    var contextMenuForRow:((Int)->NSMenu?)?
    var navigateFolder:((Bool)->Void)?
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 123 || event.keyCode == 124 {navigateFolder?(event.keyCode == 124);return}
        super.keyDown(with:event)
    }
    /// Dragging rows within Bivio moves them; dragging them out to Finder or another app copies, so
    /// a file never leaves the project by accident.
    static func dragOperations(for context:NSDraggingContext)->NSDragOperation {context == .outsideApplication ? .copy : .move}
    override func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation {
        ProjectFileTable.dragOperations(for:context)
    }
    /// Right click on a row, or on the empty area below them (row -1).
    override func menu(for event:NSEvent)->NSMenu? {
        contextMenuForRow?(self.row(at:convert(event.locationInWindow,from:nil)))
    }
}

enum ProjectFileError:LocalizedError {
    case invalidName,extensionChanged(String),alreadyExists,building,cannotMove,nameTaken(String,String)
    var errorDescription:String? {
        switch self {
        case .invalidName:return "Enter a filename without slashes, colons, or a leading dot."
        case .extensionChanged(let ext):return "Keep the .\(ext) extension so this file remains the same type."
        case .alreadyExists:return "A file with that name already exists. Choose another name."
        case .building:return "Wait for the current compilation to finish, then try again."
        case .cannotMove:return "That can't be moved there: items move only within the project, and a folder can't go inside itself."
        case .nameTaken(let name,let folder):return "Nothing was moved: \(name) is already in \(folder)."
        }
    }
}

extension AppController {
    /// The Files sidebar's right-click menu: actions for the file or folder clicked (none for the
    /// empty area), New File and New Folder in that folder (the top of the project for the empty
    /// area), then every other item of the menu bar's File menu, copied from it so the two always
    /// match. Items are enabled as in the menu bar (validateMenuItem).
    func fileContextMenu(for row:Int)->NSMenu? {
        guard let project else{return nil}
        let entry=sidebarRows.indices.contains(row) ? sidebarRows[row] : nil
        if entry?.pending == true {return nil}
        let menu=NSMenu()
        func item(_ title:String,_ action:Selector,_ object:URL) {
            let item=NSMenuItem(title:title,action:action,keyEquivalent:"")
            item.target=self;item.representedObject=object;menu.addItem(item)
        }
        func separator() {if let last=menu.items.last,!last.isSeparatorItem {menu.addItem(.separator())}}
        if let entry {
            let file=entry.url
            if entry.directory {
                item("Reveal in Finder",#selector(contextReveal(_:)),file)
                item("Copy Path",#selector(contextCopyPath(_:)),file)
                item("Copy Relative Path",#selector(contextCopyRelativePath(_:)),file)
            } else {
                item("Open",#selector(contextOpen(_:)),file)
                item("Open With Default App",#selector(contextOpenExternal(_:)),file)
                separator()
                item("Rename…",#selector(contextRename(_:)),file)
                item("Duplicate",#selector(contextDuplicate(_:)),file)
                if file.pathExtension.lowercased() == "tex" {item("Set as Main Document",#selector(contextSetMain(_:)),file)}
                separator()
                item("Copy Path",#selector(contextCopyPath(_:)),file)
                item("Copy Relative Path",#selector(contextCopyRelativePath(_:)),file)
                item("Reveal in Finder",#selector(contextReveal(_:)),file)
                item("File Info…",#selector(contextInfo(_:)),file)
                separator()
                item("Delete",#selector(contextDelete(_:)),file)
            }
            separator()
        }
        let folder=entry.map{$0.directory ? $0.url : $0.url.deletingLastPathComponent()} ?? project
        item("New File",#selector(contextNewFile(_:)),folder)
        item("New Folder",#selector(contextNewFolder(_:)),folder)
        if let fileMenu=NSApp.mainMenu?.items.first(where:{$0.submenu?.title == "File"})?.submenu {
            separator()
            for original in fileMenu.items {
                if original.isSeparatorItem {separator();continue}
                if original.action == #selector(newFile) || original.action == #selector(newFolder) {continue}
                if let copy=original.copy() as? NSMenuItem {menu.addItem(copy)}
            }
        }
        while menu.items.last?.isSeparatorItem == true {menu.removeItem(at:menu.items.count-1)}
        return menu
    }
    /// New File and New Folder from the right-click menu, in the folder it was opened on.
    @objc func contextNewFile(_ sender:NSMenuItem) {beginProjectCreation(folder:false,in:contextFile(sender))}
    @objc func contextNewFolder(_ sender:NSMenuItem) {beginProjectCreation(folder:true,in:contextFile(sender))}
    func contextFile(_ sender:NSMenuItem)->URL? {sender.representedObject as? URL}
    @objc func contextOpen(_ sender:NSMenuItem) {if let file=contextFile(sender) {selectFile(file)}}
    @objc func contextOpenExternal(_ sender:NSMenuItem) {if let file=contextFile(sender) {NSWorkspace.shared.open(file)}}
    @objc func contextReveal(_ sender:NSMenuItem) {if let file=contextFile(sender) {NSWorkspace.shared.activateFileViewerSelecting([file])}}
    @objc func contextCopyPath(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(file.path,forType:.string)
    }
    @objc func contextCopyRelativePath(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(relative(file),forType:.string)
    }
    @objc func contextSetMain(_ sender:NSMenuItem) {
        guard !isBuilding,let file=contextFile(sender),saveCurrent() else{return}
        main=file;revision += 1;storeManifest();refreshFiles()
        exportMenuItem.toolTip="Save \(file.deletingPathExtension().lastPathComponent).pdf beside \(file.lastPathComponent)"
        requestBuild()
    }
    @objc func contextRename(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        let dialog=NSAlert();dialog.messageText="Rename \(file.lastPathComponent)"
        dialog.informativeText=file.pathExtension.lowercased() == "tex" ? "References such as \\input and \\include are not changed automatically. Keep the .tex extension." : "Enter a new name. The file stays in the same folder."
        dialog.addButton(withTitle:"Rename");dialog.addButton(withTitle:"Cancel")
        let field=NSTextField(string:file.lastPathComponent);field.frame=NSRect(x:0,y:0,width:390,height:24)
        field.setAccessibilityLabel("New filename");dialog.accessoryView=field
        dialog.window.initialFirstResponder=field
        guard dialog.runModal() == .alertFirstButtonReturn else{return}
        do {try renameProjectFile(file,to:field.stringValue)} catch {alert("Could not rename file",error.localizedDescription)}
    }
    @discardableResult func renameProjectFile(_ file:URL,to proposed:String) throws->URL {
        guard !isBuilding else{throw ProjectFileError.building}
        var name=proposed.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,!name.hasPrefix("."),!name.contains("/"),!name.contains(":"),!name.contains("\n"),!name.contains("\r"),!name.contains("\0") else{throw ProjectFileError.invalidName}
        let ext=file.pathExtension
        if (name as NSString).pathExtension.isEmpty,!ext.isEmpty {name += "."+ext}
        guard (name as NSString).pathExtension.lowercased() == ext.lowercased() else{throw ProjectFileError.extensionChanged(ext)}
        let target=file.deletingLastPathComponent().appendingPathComponent(name)
        if file.path == target.path {return file}
        guard !fm.fileExists(atPath:target.path) else{throw ProjectFileError.alreadyExists}
        guard saveCurrent() else{return file}
        try fm.moveItem(at:file,to:target)
        let wasMain=main?.path == file.path
        if current?.path == file.path {current=target;fileTitle.stringValue=relative(target)}
        if wasMain {main=target;storeManifest();exportMenuItem.toolTip="Save \(target.deletingPathExtension().lastPathComponent).pdf beside \(target.lastPathComponent)"}
        if exportedPDF?.path == file.path {exportedPDF=target}
        if ext.lowercased() != "pdf" {
            revision += 1;lastCompiledRevision = -1;pendingForward=nil;syncRequest=UUID()
        }
        refreshFiles();if let project=project {fingerprints=snapshot(project)}
        if wasMain {requestBuild()}
        return target
    }
    @discardableResult func duplicateProjectFile(_ file:URL) throws->URL {
        let folder=file.deletingLastPathComponent(),stem=file.deletingPathExtension().lastPathComponent
        var n=1
        while true {
            let suffix=n == 1 ? " copy" : " copy \(n)"
            var target=folder.appendingPathComponent(stem+suffix)
            if !file.pathExtension.isEmpty {target=target.appendingPathExtension(file.pathExtension)}
            if !fm.fileExists(atPath:target.path) {
                guard saveCurrent() else{return file}
                try fm.copyItem(at:file,to:target);refreshFiles()
                if let project=project {fingerprints=snapshot(project)}
                return target
            }
            n += 1
        }
    }
    /// Deletes straight away, without asking: the file goes to the Trash, where it can be put back.
    @objc func contextDelete(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        do {
            try deleteProjectFile(file)
            status.stringValue="Moved \(file.lastPathComponent) to the Trash"+(main == nil ? " • No .tex file left to compile" : "")
        } catch {status.stringValue="Could not delete \(file.lastPathComponent): \(error.localizedDescription)"}
    }
    /// Moves a project file to the Trash and updates everything that pointed at it.
    /// Returns where the Trash put it.
    @discardableResult func deleteProjectFile(_ file:URL) throws->URL? {
        guard !isBuilding else{throw ProjectFileError.building}
        let path=file.standardizedFileURL.path
        let wasCurrent=current?.standardizedFileURL.path == path,wasMain=main?.standardizedFileURL.path == path
        if wasCurrent {dirty=false;window.isDocumentEdited=false}   // its edits go with it
        else {guard saveCurrent() else{return nil}}
        if viewingFile?.standardizedFileURL.path == path {backToDocumentPDF()}
        var trashed:NSURL?
        try fm.trashItem(at:file,resultingItemURL:&trashed)
        if exportedPDF?.standardizedFileURL.path == path {exportedPDF=nil}
        files=sourceFiles(project ?? file.deletingLastPathComponent())
        if wasMain {
            main=files.first{$0.pathExtension.lowercased() == "tex"}
            storeManifest()
            if let main {exportMenuItem.toolTip="Save \(main.deletingPathExtension().lastPathComponent).pdf beside \(main.lastPathComponent)"}
        }
        if wasCurrent {
            current=nil;fileTitle.stringValue="No source file";setEditor("")
            if let next=main ?? files.first(where:{!isProjectPreviewFile($0)}) {selectFile(next)}
        }
        refreshFiles();if let project=project {fingerprints=snapshot(project)}
        if file.pathExtension.lowercased() != "pdf" || wasMain {
            // A deleted chapter, figure or style can change the document.
            revision += 1;lastCompiledRevision = -1;pendingForward=nil;syncRequest=UUID()
            if main != nil && (auto.state == .on || wasMain) {requestBuild()}
        }
        if wasMain && main == nil {status.stringValue="No .tex file left to compile"}
        return trashed as URL?
    }
    @objc func contextDuplicate(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        do {try duplicateProjectFile(file)} catch {alert("Could not duplicate file",error.localizedDescription)}
    }
    func fileInfoText(_ file:URL) throws->String {
        let info=try fm.attributesOfItem(atPath:file.path)
        let formatter=DateFormatter();formatter.dateStyle = .medium;formatter.timeStyle = .short
        func date(_ value:Any?)->String {(value as? Date).map{formatter.string(from:$0)} ?? "Not available"}
        let bytes=(info[.size] as? NSNumber)?.int64Value ?? 0
        let kind=UTType(filenameExtension:file.pathExtension)?.localizedDescription ?? file.pathExtension.uppercased()
        var rows=["Name: \(file.lastPathComponent)","Kind: \(kind)","Size: \(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)) (\(bytes) bytes)","Created: \(date(info[.creationDate]))","Modified: \(date(info[.modificationDate]))","Location: \(file.path)"]
        if file.pathExtension.lowercased() == "pdf",let document=PDFDocument(url:file) {
            rows += ["","PDF properties","Pages: \(document.pageCount)","Encrypted: \(document.isEncrypted ? "Yes" : "No")"]
            let attrs=document.documentAttributes ?? [:]
            for (name,key) in [("Title",PDFDocumentAttribute.titleAttribute),("Author",.authorAttribute),("Subject",.subjectAttribute),("Keywords",.keywordsAttribute),("Creator",.creatorAttribute),("Producer",.producerAttribute),("PDF created",.creationDateAttribute),("PDF modified",.modificationDateAttribute)] {
                if let value=attrs[key] {
                    let text=value is Date ? date(value) : (value as? [String])?.joined(separator:", ") ?? String(describing:value)
                    if !text.isEmpty {rows.append("\(name): \(text)")}
                }
            }
        }
        return rows.joined(separator:"\n")
    }
    @objc func contextInfo(_ sender:NSMenuItem) {
        guard let file=contextFile(sender) else{return}
        do {
            let dialog=NSAlert();dialog.messageText="File Info — \(file.lastPathComponent)";dialog.addButton(withTitle:"Close")
            let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:490,height:310));scroll.hasVerticalScroller=true
            let text=NSTextView(frame:scroll.bounds);text.isEditable=false;text.isSelectable=true;text.font = .systemFont(ofSize:12)
            text.textContainerInset=NSSize(width:8,height:8);text.isHorizontallyResizable=false;text.autoresizingMask=[.width]
            text.textContainer?.widthTracksTextView=true;text.string=try fileInfoText(file)
            text.setAccessibilityLabel("File metadata");scroll.documentView=text;dialog.accessoryView=scroll
            dialog.runModal()
        } catch {alert("Could not read file information",error.localizedDescription)}
    }
}
