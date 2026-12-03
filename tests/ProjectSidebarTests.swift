import AppKit

func runProjectSidebarTests(_ app:AppController,_ t:TestReport) {
    do {
        let root=t.folder.appendingPathComponent("project"),fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let main=root.appendingPathComponent("main.tex")
        try "\\documentclass{article}\n\\begin{document}\n\\section{Overview}Sidebar test.\n\\end{document}".write(to:main,atomically:true,encoding:.utf8)
        app.auto.state = .off;app.openProject(main)
        try require(waitUntil{!app.isBuilding},"Initial compilation timed out")
        func menuItem(_ menu:String,_ title:String)throws->NSMenuItem {
            guard let item=NSApp.mainMenu?.items.first(where:{$0.title == menu})?.submenu?.items.first(where:{$0.title == title}) else {throw NSError(domain:"SidebarTest",code:1,userInfo:[NSLocalizedDescriptionKey:"Missing menu item \(menu) → \(title)"])}
            return item
        }
        func invoke(_ menu:String,_ title:String)throws {
            let item=try menuItem(menu,title);try require(NSApp.sendAction(item.action!,to:item.target,from:item),"Menu action did not run")
        }
        func submit(_ name:String)throws {
            guard let field=app.creationField,let editor=field.currentEditor() as? NSTextView else{throw NSError(domain:"SidebarTest",code:2,userInfo:[NSLocalizedDescriptionKey:"Inline naming field did not receive focus"])}
            field.stringValue=name
            try require(app.control(field,textView:editor,doCommandBy:#selector(NSResponder.insertNewline(_:))),"Return not handled")
        }
        func select(_ url:URL)throws {
            guard let row=app.sidebarRow(for:url) else{throw NSError(domain:"SidebarTest",code:3,userInfo:[NSLocalizedDescriptionKey:"Missing sidebar row \(url.path)"])}
            app.changing=true;app.fileTable.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);app.changing=false
        }
        let build=try menuItem("Build","Recompile")
        t.check(build.keyEquivalent == "\r" && build.keyEquivalentModifierMask == .command,"Recompile remains in the Build menu with Command-Enter")
        try invoke("Build","Auto Compile")
        t.check(app.auto.state == .on && app.prefs.bool(forKey:"auto"),"Auto Compile menu toggles and saves its checked state")
        try require(waitUntil{!app.isBuilding},"Auto compilation timed out")
        try invoke("Build","Auto Compile")
        t.check(app.auto.state == .off,"Auto Compile menu toggles off")
        let originalHeight=windowRect(app.fileTable.enclosingScrollView!).height
        app.outlineButton.performClick(nil);app.window.contentView?.layoutSubtreeIfNeeded()
        t.check(app.outlineScroll.isHidden && app.prefs.bool(forKey:"outlineCollapsed") && windowRect(app.fileTable.enclosingScrollView!).height>originalHeight+150,"Collapsing Outline frees sidebar space and persists the choice")
        capture(app.window,"outline-collapsed",t)
        app.outlineButton.performClick(nil)
        t.check(!app.outlineScroll.isHidden && !app.prefs.bool(forKey:"outlineCollapsed"),"Outline expands again")
        try invoke("File","New Folder")
        t.check(app.window.attachedSheet == nil && app.pendingCreation?.folder == true,"New Folder opens an inline naming field without a dialog")
        try submit("chapters")
        let folder=root.appendingPathComponent("chapters")
        t.check(fm.fileExists(atPath:folder.path) && app.sidebarRow(for:folder) != nil,"Empty folders appear in Files immediately")
        try select(folder);try invoke("File","New File")
        capture(app.window,"inline-new-file",t)
        try submit("intro.tex")
        let child=folder.appendingPathComponent("intro.tex")
        t.check(app.current?.path == child.path && app.files.contains(where:{$0.path == child.path}) && app.sidebarRow(for:child) != nil,"New File creates and opens a file inside the selected folder")
        app.toggleSidebarFolder(folder)
        t.check(app.sidebarRow(for:child) == nil && app.files.contains(where:{$0.path == child.path}),"Collapsing a folder hides its rows while keeping its files available to builds")
        app.selectFile(main);app.selectFile(child)
        t.check(app.sidebarRow(for:child) != nil && app.sidebarRows[app.fileTable.selectedRow].url.path == child.path,"Opening nested source expands its ancestors and selects its row")
        try select(folder);try invoke("File","New File");try submit("intro.tex")
        let unchanged=try String(contentsOf:child,encoding:.utf8)
        t.check(app.pendingCreation?.error != nil && unchanged.isEmpty,"Duplicate names show an inline error without replacing the existing file")
        if let field=app.creationField,let editor=field.currentEditor() as? NSTextView {_=app.control(field,textView:editor,doCommandBy:#selector(NSResponder.cancelOperation(_:)))}
        t.check(app.pendingCreation == nil && app.sidebarRows.allSatisfy{!$0.pending},"Escape cancels inline creation")
        for name in ["../escape.tex",".bivio","bad/name.tex"] {
            do {_=try app.createSidebarItem(name:name,parent:folder,folder:false);t.fail("Invalid name accepted: \(name)")}
            catch ProjectFileError.invalidName {t.pass("Rejects invalid filename \(name)")}
        }
        let outside=t.folder.appendingPathComponent("outside");try fm.createDirectory(at:outside,withIntermediateDirectories:true)
        let link=root.appendingPathComponent("outside-link");try fm.createSymbolicLink(at:link,withDestinationURL:outside)
        app.refreshFiles()
        t.check(app.sidebarRow(for:link) == nil,"Folders linked outside the project are excluded")
        do {_=try app.createSidebarItem(name:"escape.tex",parent:link,folder:false);t.fail("Created through outside-project link")}
        catch {t.pass("Creation rejects a folder outside the project boundary")}
        app.editor.insertText("\\documentclass{article}\n\\begin{document}\n\\section{Introduction}A new chapter.\n\\end{document}",replacementRange:NSRange(location:0,length:0))
        let mainItem=NSMenuItem();mainItem.representedObject=child;app.contextSetMain(mainItem)
        try require(waitUntil{!app.isBuilding},"Main document update timed out")
        app.window.contentView?.layoutSubtreeIfNeeded()
        let row=app.sidebarRow(for:child)!,cell=app.fileTable.view(atColumn:0,row:row,makeIfNecessary:true)!
        let stars=cell.subviews.compactMap{$0 as? NSImageView}.filter{$0.toolTip == "Main document"}
        t.check(stars.count == 1 && abs(stars[0].frame.maxX-cell.bounds.maxX+10)<2,"Main document star is right-aligned in the file row")
        let text=allText(in:app.window.contentView!)
        t.check(!text.contains("Main Document") && !text.contains("Insert…"),"Main Document section and Insert popup are absent")
        func buttons(_ view:NSView)->[NSButton] {((view as? NSButton).map{[$0]} ?? []) + view.subviews.flatMap{buttons($0)}}
        t.check(!buttons(app.window.contentView!).contains{["Recompile","Auto","+"].contains($0.title) && $0.toolTip != "Zoom In"},"File creation and compilation buttons are absent from the window")
        capture(app.window,"folders-and-main-star",t)
    } catch {t.fail(error.localizedDescription)}
    t.finish()
}
