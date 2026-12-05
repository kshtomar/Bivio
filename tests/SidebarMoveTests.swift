import AppKit

/// Covers Sources/SidebarMoves.swift (drag to move in the Files sidebar), the right-click menu in
/// Sources/FileActions.swift, and Sources/BuildCleanup.swift (Build → Delete Old Builds…).
func runSidebarMoveTests(_ app:AppController,_ t:TestReport) {
    do {try checkSidebarMoves(app,t)} catch {t.fail(error.localizedDescription)}
    t.finish()
}

/// A drag in progress, as AppKit hands it to the table's data source.
private final class TestDrag:NSObject,NSDraggingInfo {
    let pasteboard:NSPasteboard,source:Any?
    init(_ urls:[URL],from source:Any?) {
        pasteboard=NSPasteboard(name:NSPasteboard.Name("bivio-test-drag-\(UUID().uuidString)"))
        pasteboard.clearContents();pasteboard.writeObjects(urls.map{$0 as NSURL});self.source=source
    }
    var draggingDestinationWindow:NSWindow? {nil}
    var draggingSourceOperationMask:NSDragOperation {.move}
    var draggingLocation:NSPoint {.zero}
    var draggedImageLocation:NSPoint {.zero}
    var draggedImage:NSImage? {nil}
    var draggingPasteboard:NSPasteboard {pasteboard}
    var draggingSource:Any? {source}
    var draggingSequenceNumber:Int {1}
    func slideDraggedImage(to screenPoint:NSPoint) {}
    var draggingFormation:NSDraggingFormation = .default
    var animatesToDestination=false
    var numberOfValidItemsForDrop=1
    func enumerateDraggingItems(options:NSDraggingItemEnumerationOptions=[],for view:NSView?,classes:[AnyClass],searchOptions:[NSPasteboard.ReadingOptionKey:Any]=[:],using block:(NSDraggingItem,Int,UnsafeMutablePointer<ObjCBool>)->Void) {}
    var springLoadingHighlight:NSSpringLoadingHighlight {.none}
    func resetSpringLoading() {}
}

private func checkSidebarMoves(_ app:AppController,_ t:TestReport) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("Moves"),chapters=root.appendingPathComponent("chapters"),drafts=root.appendingPathComponent("drafts")
    try? fm.removeItem(at:root)
    for folder in [chapters,drafts,chapters.appendingPathComponent("sub")] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let main=root.appendingPathComponent("main.tex"),notes=root.appendingPathComponent("notes.tex"),intro=chapters.appendingPathComponent("intro.tex")
    try "\\documentclass{article}\n\\begin{document}\nMoves.\n\\end{document}\n".write(to:main,atomically:true,encoding:.utf8)
    for file in [notes,intro] {try "Text.\n".write(to:file,atomically:true,encoding:.utf8)}
    app.auto.state = .off;app.openProject(main)
    guard waitUntil(60,{!app.isBuilding}) else {t.fail("The fixture project builds");return}
    app.expandedFolders.formUnion([chapters.path,drafts.path]);app.refreshSidebar()
    func real(_ url:URL?)->String {url.map{Sandbox.real($0)} ?? "nil"}

    // 1. What may move where.
    let outside=t.folder.appendingPathComponent("outside.tex");try "x".write(to:outside,atomically:true,encoding:.utf8)
    t.check(app.canMoveSidebarItems([notes],into:chapters) && !app.canMoveSidebarItems([notes],into:root) && !app.canMoveSidebarItems([chapters],into:chapters)
            && !app.canMoveSidebarItems([chapters],into:chapters.appendingPathComponent("sub")) && !app.canMoveSidebarItems([outside],into:chapters)
            && !app.canMoveSidebarItems([notes],into:intro),
            "Items move only within the project, into a folder, never into themselves, and not where they already are")

    // 2. A real drop through the table's data source moves the file.
    guard let chaptersRow=app.sidebarRow(for:chapters) else {t.fail("The chapters folder is listed");return}
    let drag=TestDrag([notes],from:app.fileTable)
    let proposal=app.tableView(app.fileTable,validateDrop:drag,proposedRow:chaptersRow,proposedDropOperation:.on)
    let accepted=app.tableView(app.fileTable,acceptDrop:drag,row:chaptersRow,dropOperation:.on)
    let movedNotes=chapters.appendingPathComponent("notes.tex")
    t.check(proposal == .move && accepted && fm.fileExists(atPath:movedNotes.path) && !fm.fileExists(atPath:notes.path) && app.sidebarRow(for:movedNotes) != nil,
            "Dropping a file on a folder moves it there, and the sidebar shows it")
    let foreign=TestDrag([movedNotes],from:nil)
    t.check(app.tableView(app.fileTable,validateDrop:foreign,proposedRow:chaptersRow,proposedDropOperation:.on) == [],"Drags from outside the sidebar (Finder, other apps) aren't accepted")
    if let introRow=app.sidebarRow(for:intro) {
        t.check(real(app.sidebarDropFolder(row:introRow,operation:.on)) == real(chapters) && real(app.sidebarDropFolder(row:introRow,operation:.above)) == real(chapters)
                && real(app.sidebarDropFolder(row:app.sidebarRows.count,operation:.above)) == real(root),
                "A drop on or beside a file lands in its folder, and one below the last row at the top of the project")
    }
    t.check(ProjectFileTable.dragOperations(for:.outsideApplication) == .copy && ProjectFileTable.dragOperations(for:.withinApplication) == .move,
            "Dragging out to Finder copies; dragging within the sidebar moves")

    // 3. The open file and the main document follow what moves.
    app.selectFile(intro)
    try app.moveSidebarItems([chapters],into:drafts)
    let movedIntro=drafts.appendingPathComponent("chapters/intro.tex")
    t.check(real(app.current) == real(movedIntro) && app.fileTitle.stringValue == "drafts/chapters/intro.tex" && app.expandedFolders.contains(drafts.appendingPathComponent("chapters").path),
            "Moving a folder moves the open file inside it, and the folder stays expanded (open: \(app.current?.path ?? "none"))")
    try app.moveSidebarItems([main],into:drafts)
    _=waitUntil(60,{!app.isBuilding})
    let manifest=(try? JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent(".bivio/project.json")))) as? [String:String]
    t.check(real(app.main) == real(drafts.appendingPathComponent("main.tex")) && manifest?["main"] == "drafts/main.tex","Moving the main document keeps it the main document (project settings: \(manifest?["main"] ?? "nil"))")

    // 4. A name already taken: nothing moves, and the message says why.
    let clash=root.appendingPathComponent("intro.tex");try "Other.\n".write(to:clash,atomically:true,encoding:.utf8);app.refreshFiles()
    var message=""
    do {try app.moveSidebarItems([clash],into:drafts.appendingPathComponent("chapters"))} catch {message=error.localizedDescription}
    t.check(message.contains("intro.tex is already in drafts/chapters") && fm.fileExists(atPath:clash.path) && (try? String(contentsOf:movedIntro,encoding:.utf8)) == "Text.\n",
            "A name already in the target folder stops the move and leaves both files as they were (\(message))")

    // 5. Right-click menus carry every File menu item; New File/Folder go into the folder clicked.
    guard let fileMenu=NSApp.mainMenu?.items.first(where:{$0.submenu?.title == "File"})?.submenu else {t.fail("The File menu exists");return}
    let fileTitles=fileMenu.items.filter{!$0.isSeparatorItem}.map(\.title)
    let draftsChapters=drafts.appendingPathComponent("chapters")
    app.expandedFolders.formUnion([draftsChapters.path]);app.refreshSidebar()
    guard let fileRow=app.sidebarRow(for:movedIntro),let folderRow=app.sidebarRow(for:draftsChapters),
          let onFile=app.fileContextMenu(for:fileRow),let onFolder=app.fileContextMenu(for:folderRow),let onEmpty=app.fileContextMenu(for:-1) else {t.fail("Right-click menus open on a file, a folder and the empty area");return}
    for (name,menu) in [("file",onFile),("folder",onFolder),("empty area",onEmpty)] {
        let titles=menu.items.map(\.title)
        let missing=fileTitles.filter{!titles.contains($0)},doubled=["New File","New Folder"].filter{title in titles.filter{$0 == title}.count != 1}
        t.check(missing.isEmpty && doubled.isEmpty,"The right-click menu on a \(name) has every File menu item once (missing: \(missing); not exactly once: \(doubled))")
    }
    t.check(onFile.items.map(\.title).contains("Rename…") && onFolder.items.map(\.title).contains("Reveal in Finder") && !onEmpty.items.map(\.title).contains("Rename…"),
            "File and folder actions appear on files and folders, not on the empty area")
    func newFolderTarget(_ menu:NSMenu)->String? {
        guard let item=menu.items.first(where:{$0.title == "New Folder"}),let action=item.action else{return nil}
        NSApp.sendAction(action,to:item.target,from:item)
        defer {app.cancelProjectCreation()}
        return app.pendingCreation.map{real($0.parent)}
    }
    t.check(newFolderTarget(onFile) == real(draftsChapters) && newFolderTarget(onFolder) == real(draftsChapters) && newFolderTarget(onEmpty) == real(root),
            "New Folder from the right-click menu goes in the folder clicked (or the file's folder, or the top of the project)")

    // 6. Build → Delete Old Builds keeps the build on screen.
    for _ in 0..<3 {app.requestBuild();_=waitUntil(60,{!app.isBuilding})}
    let builds=root.appendingPathComponent(".bivio/builds")
    func buildFolders()->[String] {((try? fm.contentsOfDirectory(atPath:builds.path)) ?? []).sorted()}
    let before=buildFolders(),shown=app.lastGoodPDF?.deletingLastPathComponent().lastPathComponent
    var asked:(Int,Int64)?
    app.confirmBuildCleanup={count,bytes in asked=(count,bytes);return false}
    app.deleteOldBuilds()
    t.check(asked?.0 == before.count-1 && (asked?.1 ?? 0) > 0 && buildFolders() == before,"Delete Old Builds asks first, counting every build but the one shown, and Cancel deletes nothing (\(before.count) builds)")
    app.confirmBuildCleanup={_,_ in true}
    app.deleteOldBuilds();app.confirmBuildCleanup=nil
    t.check(before.count > 1 && buildFolders() == [shown ?? "?"] && app.lastGoodPDF.map{fm.fileExists(atPath:$0.path)} == true,
            "Deleting old builds keeps only the build in the preview (left: \(buildFolders()))")
    t.check(NSApp.mainMenu?.items.first(where:{$0.submenu?.title == "Build"})?.submenu?.items.contains{$0.title == "Delete Old Builds…"} == true,"Build → Delete Old Builds… is in the menu")

    try checkMultipleSelection(app,t,root)
}

/// Shift/Command-click selects several items without opening them; dragging moves them all, and an
/// item inside a selected folder moves with the folder rather than separately.
private func checkMultipleSelection(_ app:AppController,_ t:TestReport,_ root:URL) throws {
    let fm=FileManager.default
    let bin=root.appendingPathComponent("bin"),pack=root.appendingPathComponent("pack"),inner=pack.appendingPathComponent("inner.tex")
    try fm.createDirectory(at:bin,withIntermediateDirectories:true);try fm.createDirectory(at:pack,withIntermediateDirectories:true)
    let loose=(1...3).map{root.appendingPathComponent("m\($0).tex")}
    for file in loose+[inner] {try "Text.\n".write(to:file,atomically:true,encoding:.utf8)}
    app.refreshFiles();app.expandedFolders.formUnion([pack.path,bin.path]);app.refreshSidebar()
    func real(_ url:URL?)->String {url.map{Sandbox.real($0)} ?? "nil"}
    t.check(app.fileTable.allowsMultipleSelection,"Files allows selecting several items")
    t.check(app.topLevelSidebarItems([pack,inner,loose[0],loose[0]]).map{real($0)} == [real(pack),real(loose[0])],"An item inside a selected folder, or listed twice, counts once")

    // Selecting several rows opens none of them.
    let open=app.current
    let rows=loose.compactMap{app.sidebarRow(for:$0)}
    app.fileTable.selectRowIndexes(IndexSet(rows),byExtendingSelection:false)
    _=waitUntil(0.3,{false})
    t.check(rows.count == 3 && app.fileTable.selectedRowIndexes.count == 3 && real(app.current) == real(open),"Selecting several files opens none of them (open: \(app.current?.lastPathComponent ?? "none"))")

    // Dragging the selection moves all of it, and it stays selected in its new place.
    guard let binRow=app.sidebarRow(for:bin) else {t.fail("The bin folder is listed");return}
    let drag=TestDrag(loose,from:app.fileTable)
    let accepted=app.tableView(app.fileTable,validateDrop:drag,proposedRow:binRow,proposedDropOperation:.on) == .move
        && app.tableView(app.fileTable,acceptDrop:drag,row:binRow,dropOperation:.on)
    let moved=loose.map{bin.appendingPathComponent($0.lastPathComponent)}
    let selected=Set(app.fileTable.selectedRowIndexes.compactMap{app.sidebarRows.indices.contains($0) ? real(app.sidebarRows[$0].url) : nil})
    t.check(accepted && moved.allSatisfy{fm.fileExists(atPath:$0.path)} && loose.allSatisfy{!fm.fileExists(atPath:$0.path)} && selected == Set(moved.map{real($0)}),
            "Dragging three selected files moves all three, and they stay selected (\(selected.count) selected)")

    // A folder and a file inside it, dragged together, move as one.
    try app.moveSidebarItems([pack,inner],into:bin)
    t.check(fm.fileExists(atPath:bin.appendingPathComponent("pack/inner.tex").path) && !fm.fileExists(atPath:pack.path) && !fm.fileExists(atPath:bin.appendingPathComponent("inner.tex").path),
            "A folder dragged with a file inside it moves once, with the file still inside")
}

