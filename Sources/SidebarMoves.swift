import AppKit

/// Moving files and folders inside the project by dragging them in the Files sidebar.
///
/// - Drop on a folder to move into it, on a file to move beside it (into its folder), or below the
///   last row or on the empty area to move to the top of the project.
/// - Only items from this sidebar can be dropped, and only into this project. A folder can't go
///   into itself or a folder inside it, and nothing replaces an existing file or folder.
/// - The open file, the main document and the exported PDF follow the items they belong to, like a
///   rename. TeX references such as \input{chapter} are not rewritten.
/// - Shift- or Command-click to select several files and folders, then drag any of them to move them
///   all. An item inside a selected folder moves with that folder.
/// - Dragging out of the sidebar to Finder or another app copies; it never moves a file out of the
///   project.
extension AppController {

    /// Lets the file table start drags of its rows and accept drops of them.
    func configureSidebarDragAndDrop() {
        fileTable.registerForDraggedTypes([.fileURL])   // move within, copy out: ProjectFileTable
        fileTable.allowsMultipleSelection=true           // Shift/Command-click several, drag them together
        fileTable.draggingDestinationFeedbackStyle = .regular
    }

    /// The folder a drop at `row` lands in: the folder dropped on, the folder of the file dropped on
    /// or above, or the project's top level.
    func sidebarDropFolder(row:Int,operation:NSTableView.DropOperation)->URL? {
        guard let project else{return nil}
        guard sidebarRows.indices.contains(row) else{return project}
        let entry=sidebarRows[row]
        if entry.pending {return entry.url}
        if operation == .on && entry.directory {return entry.url}
        return entry.url.deletingLastPathComponent()
    }

    /// Whether every item can move into `folder`: all inside the project, the folder is the project
    /// or a real folder inside it, no folder goes into itself or a folder inside it, and at least one
    /// item isn't there already.
    /// The items to move: each once, leaving out any inside another selected folder (it moves with it).
    func topLevelSidebarItems(_ items:[URL])->[URL] {
        var seen=Set<String>()
        let unique=items.filter{seen.insert(Sandbox.real($0)).inserted}
        let paths=unique.map{Sandbox.real($0)}
        return unique.filter{item in let real=Sandbox.real(item);return !paths.contains{real.hasPrefix($0+"/")}}
    }
    func canMoveSidebarItems(_ all:[URL],into folder:URL)->Bool {
        let items=topLevelSidebarItems(all)
        guard let project,!items.isEmpty else{return false}
        let root=Sandbox.real(project),target=Sandbox.real(folder)
        guard target == root || isInsideProject(folder,root:project),
              (try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])).map({$0.isDirectory == true && $0.isSymbolicLink != true}) == true,
              !target.split(separator:"/").contains(where:{projectDataFolders.contains(String($0))}) else{return false}
        var somethingMoves=false
        for item in items {
            let real=Sandbox.real(item)
            guard isInsideProject(item,root:project),fm.fileExists(atPath:item.path) else{return false}
            if target == real || target.hasPrefix(real+"/") {return false}   // into itself or a folder inside it
            if Sandbox.real(item.deletingLastPathComponent()) != target {somethingMoves=true}
        }
        return somethingMoves
    }

    /// Moves the items into `folder` and returns their new locations. Saves the open file first;
    /// refuses during a build and before moving anything if a name is already taken there.
    @discardableResult func moveSidebarItems(_ all:[URL],into folder:URL) throws->[URL] {
        let items=topLevelSidebarItems(all)
        guard !isBuilding else{throw ProjectFileError.building}
        guard canMoveSidebarItems(items,into:folder),let project else{throw ProjectFileError.cannotMove}
        let target=Sandbox.real(folder)
        let moving=items.filter{Sandbox.real($0.deletingLastPathComponent()) != target}
        for item in moving where fm.fileExists(atPath:folder.appendingPathComponent(item.lastPathComponent).path) {
            throw ProjectFileError.nameTaken(item.lastPathComponent,folder.path == project.path ? "the top of the project" : relative(folder))
        }
        guard saveCurrent() else{return items}
        cancelProjectCreation()
        var moves:[(from:URL,to:URL)]=[]
        do {
            for item in moving {
                let destination=folder.appendingPathComponent(item.lastPathComponent)
                try fm.moveItem(at:item,to:destination);moves.append((item,destination))
            }
        } catch {
            // Put back what already moved, so a failure leaves the project as it was.
            for move in moves.reversed() {try? fm.moveItem(at:move.to,to:move.from)}
            throw error
        }
        func rebase(_ url:URL?)->URL? {
            guard let url else{return nil}
            for move in moves {
                if url.path == move.from.path {return move.to}
                if url.path.hasPrefix(move.from.path+"/") {return URL(fileURLWithPath:move.to.path+url.path.dropFirst(move.from.path.count))}
            }
            return url
        }
        let wasMain=main.map{rebase($0)?.path != $0.path} ?? false
        current=rebase(current);main=rebase(main);exportedPDF=rebase(exportedPDF);viewingFile=rebase(viewingFile)
        expandedFolders=Set(expandedFolders.map{rebase(URL(fileURLWithPath:$0))?.path ?? $0})
        if let current {fileTitle.stringValue=relative(current)}
        if wasMain,let main {storeManifest();exportMenuItem.toolTip="Save \(main.deletingPathExtension().lastPathComponent).pdf beside \(main.lastPathComponent)"}
        // Sources moved: the last PDF no longer matches their paths (SyncTeX records them).
        if moves.contains(where:{!isProjectPreviewFile($0.from)}) {
            revision += 1;lastCompiledRevision = -1;pendingForward=nil;syncRequest=UUID()
        }
        expandedFolders.insert(folder.path)
        refreshFiles();fingerprints=snapshot(project)
        if let first=moves.first?.to {revealSidebarFile(first)}
        if moves.count > 1 {   // keep everything that moved selected, in its new place
            let wasChanging=changing;changing=true
            fileTable.selectRowIndexes(IndexSet(moves.compactMap{sidebarRow(for:$0.to)}),byExtendingSelection:false)
            changing=wasChanging
        }
        status.stringValue=moves.count == 1 ? "Moved \(moves[0].to.lastPathComponent) to \(folder.path == project.path ? "the top of the project" : relative(folder))" : "Moved \(moves.count) items"
        if wasMain || auto.state == .on {requestBuild()}
        return moves.map(\.to)
    }

    // MARK: Table drag and drop (the file table's data source)

    func sidebarDraggedURLs(_ info:NSDraggingInfo)->[URL]? {
        guard info.draggingSource as? NSTableView === fileTable,
              let urls=info.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],!urls.isEmpty else{return nil}
        return urls
    }
    func sidebarPasteboardWriter(row:Int)->NSPasteboardWriting? {
        guard sidebarRows.indices.contains(row),!sidebarRows[row].pending else{return nil}
        return sidebarRows[row].url as NSURL
    }
    func validateSidebarDrop(_ info:NSDraggingInfo,row:Int,operation:NSTableView.DropOperation)->NSDragOperation {
        guard !isBuilding,let items=sidebarDraggedURLs(info),let folder=sidebarDropFolder(row:row,operation:operation),
              canMoveSidebarItems(items,into:folder),let project else{return []}
        // Highlight the folder that receives the items: the whole list for the top of the project.
        if Sandbox.real(folder) == Sandbox.real(project) {fileTable.setDropRow(-1,dropOperation:.on)}
        else if let folderRow=sidebarRow(for:folder) {fileTable.setDropRow(folderRow,dropOperation:.on)}
        return .move
    }
    func acceptSidebarDrop(_ info:NSDraggingInfo,row:Int,operation:NSTableView.DropOperation)->Bool {
        guard let items=sidebarDraggedURLs(info),let folder=sidebarDropFolder(row:row,operation:operation) else{return false}
        do {try moveSidebarItems(items,into:folder);return true}
        catch {status.stringValue=error.localizedDescription;NSSound.beep();return false}
    }
}
