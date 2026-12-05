import AppKit

struct ProjectSidebarRow {
    let url:URL
    let directory:Bool
    let depth:Int
    var pending=false
}
struct PendingProjectCreation {
    let parent:URL
    let folder:Bool
    var name=""
    var error:String?
}

extension AppController {
    func sidebarRow(for url:URL)->Int? {sidebarRows.firstIndex{!$0.pending && $0.url.standardizedFileURL.path == url.standardizedFileURL.path}}

    func refreshSidebar(select selection:URL?=nil) {
        guard let project else{return}
        // Keep a selection of several items (being gathered to drag) across a refresh.
        let kept=selection == nil && fileTable.selectedRowIndexes.count > 1 ? fileTable.selectedRowIndexes.compactMap{sidebarRows.indices.contains($0) && !sidebarRows[$0].pending ? sidebarRows[$0].url : nil} : []
        let oldSelection=selection ?? (sidebarRows.indices.contains(fileTable.selectedRow) ? sidebarRows[fileTable.selectedRow].url : current)
        let editing=creationField?.currentEditor() != nil
        var rows:[ProjectSidebarRow]=[]
        func append(_ folder:URL,_ depth:Int) {
            guard depth<64,rows.count<4000 else{return}
            if let pending=pendingCreation,pending.parent.path == folder.path {
                rows.append(ProjectSidebarRow(url:folder,directory:pending.folder,depth:depth,pending:true))
            }
            let children=(try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)) ?? []
            let entries=children.compactMap { url->ProjectSidebarRow? in
                guard isInsideProject(url,root:project),let info=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else{return nil}
                if info.isDirectory == true {
                    guard info.isSymbolicLink != true else{return nil}
                    return ProjectSidebarRow(url:url,directory:true,depth:depth)
                }
                guard files.contains(where:{$0.path == url.path}) else{return nil}
                return ProjectSidebarRow(url:url,directory:false,depth:depth)
            }.sorted {
                if $0.directory != $1.directory {return $0.directory}
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            for entry in entries {
                guard rows.count<4000 else{break}
                rows.append(entry)
                if entry.directory,expandedFolders.contains(entry.url.path) {append(entry.url,depth+1)}
            }
        }
        append(project,0);sidebarRows=rows
        let wasChanging=changing;changing=true;fileTable.reloadData()
        if kept.count > 1 {fileTable.selectRowIndexes(IndexSet(kept.compactMap{sidebarRow(for:$0)}),byExtendingSelection:false)}
        else if let selected=oldSelection.flatMap({sidebarRow(for:$0)}) {fileTable.selectRowIndexes(IndexSet(integer:selected),byExtendingSelection:false)}
        else {fileTable.deselectAll(nil)}
        changing=wasChanging
        if editing {focusCreationField()}
    }

    func revealSidebarFile(_ url:URL) {
        guard let project else{return}
        var parent=url.deletingLastPathComponent()
        while isInsideProject(parent,root:project) {expandedFolders.insert(parent.path);parent=parent.deletingLastPathComponent()}
        refreshSidebar(select:url)
        if let row=sidebarRow(for:url) {fileTable.scrollRowToVisible(row)}
    }
    func toggleSidebarFolder(_ folder:URL) {
        if expandedFolders.contains(folder.path) {expandedFolders.remove(folder.path)} else {expandedFolders.insert(folder.path)}
        refreshSidebar(select:folder)
    }
    @objc func folderDisclosure(_ sender:NSButton) {
        guard sidebarRows.indices.contains(sender.tag) else{return}
        toggleSidebarFolder(sidebarRows[sender.tag].url)
    }
    func navigateSidebarFolder(expand:Bool) {
        guard sidebarRows.indices.contains(fileTable.selectedRow) else{return}
        let row=sidebarRows[fileTable.selectedRow]
        guard !row.pending else{return}
        if row.directory,expand != expandedFolders.contains(row.url.path) {toggleSidebarFolder(row.url)}
        else if !expand,let parent=sidebarRow(for:row.url.deletingLastPathComponent()) {
            let wasChanging=changing;changing=true;fileTable.selectRowIndexes(IndexSet(integer:parent),byExtendingSelection:false);changing=wasChanging
        }
    }

    func sidebarCell(row index:Int)->NSView {
        let row=sidebarRows[index],cell=NSTableCellView()
        let icon=NSImageView(image:NSImage(systemSymbolName:row.directory ? "folder" : (projectImageExtensions.contains(row.url.pathExtension.lowercased()) ? "photo" : row.url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "doc"),accessibilityDescription:nil)!)
        icon.contentTintColor = .secondaryLabelColor
        let title:NSTextField
        if row.pending {
            title=NSTextField(string:pendingCreation?.name ?? "");title.placeholderString=row.directory ? "Folder name" : "File name"
            title.font = .systemFont(ofSize:12);title.delegate=self;title.focusRingType = .exterior
            title.setAccessibilityLabel(row.directory ? "New folder name" : "New file name")
            title.toolTip=pendingCreation?.error;title.textColor=pendingCreation?.error == nil ? .labelColor : .systemRed
            creationField=title
        } else {
            title=label(row.url.lastPathComponent,size:12);title.lineBreakMode = .byTruncatingMiddle;title.toolTip=relative(row.url)
        }
        for view in [icon,title] {cell.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        cell.textField=title
        let indent=CGFloat(row.depth)*16+6
        if row.directory && !row.pending {
            let disclosure=NSButton(image:NSImage(systemSymbolName:expandedFolders.contains(row.url.path) ? "chevron.down" : "chevron.right",accessibilityDescription:nil)!,target:self,action:#selector(folderDisclosure(_:)))
            disclosure.isBordered=false;disclosure.imageScaling = .scaleProportionallyDown;disclosure.tag=index
            disclosure.setAccessibilityLabel((expandedFolders.contains(row.url.path) ? "Collapse " : "Expand ")+row.url.lastPathComponent)
            cell.addSubview(disclosure);disclosure.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([disclosure.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:indent),disclosure.widthAnchor.constraint(equalToConstant:12),disclosure.heightAnchor.constraint(equalToConstant:16),disclosure.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        }
        NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:indent+16),icon.widthAnchor.constraint(equalToConstant:15),icon.centerYAnchor.constraint(equalTo:cell.centerYAnchor),title.leadingAnchor.constraint(equalTo:icon.trailingAnchor,constant:6),title.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        if row.pending,let error=pendingCreation?.error {
            let message=label(error,size:10);message.textColor = .systemRed;message.lineBreakMode = .byTruncatingTail;message.toolTip=error
            cell.addSubview(message);message.translatesAutoresizingMaskIntoConstraints=false
            // Reserve an extra line below the editable name for validation feedback.
            for constraint in cell.constraints where constraint.firstItem === title && constraint.firstAttribute == .centerY {constraint.constant=10}
            NSLayoutConstraint.activate([message.leadingAnchor.constraint(equalTo:title.leadingAnchor),message.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-8),message.bottomAnchor.constraint(equalTo:cell.bottomAnchor,constant:-3)])
        }
        if !row.pending && !row.directory && row.url.path == main?.path {
            let star=NSImageView(image:NSImage(systemSymbolName:"star.fill",accessibilityDescription:"Main document")!)
            star.contentTintColor = .secondaryLabelColor;star.toolTip="Main document";star.setAccessibilityElement(true);star.setAccessibilityLabel("Main document")
            cell.addSubview(star);star.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([star.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-10),star.widthAnchor.constraint(equalToConstant:12),star.heightAnchor.constraint(equalToConstant:12),star.centerYAnchor.constraint(equalTo:cell.centerYAnchor),title.trailingAnchor.constraint(equalTo:star.leadingAnchor,constant:-8)])
        } else {title.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-10).isActive=true}
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return cell
    }

    /// Starts naming a new file or folder in `chosen`, or else in the selected folder (or the
    /// selected file's folder), or else at the top of the project.
    func beginProjectCreation(folder:Bool,in chosen:URL?=nil) {
        guard let project,saveCurrent() else{return}
        let selected=sidebarRows.indices.contains(fileTable.selectedRow) ? sidebarRows[fileTable.selectedRow] : nil
        let parent=chosen ?? selected.map{$0.directory ? $0.url : $0.url.deletingLastPathComponent()} ?? project
        showEditorTab();pendingCreation=PendingProjectCreation(parent:parent,folder:folder)
        var ancestor=parent
        while isInsideProject(ancestor,root:project) {expandedFolders.insert(ancestor.path);ancestor=ancestor.deletingLastPathComponent()}
        refreshSidebar();focusCreationField()
    }
    func focusCreationField() {
        guard pendingCreation != nil,let row=sidebarRows.firstIndex(where:{$0.pending}) else{return}
        fileTable.scrollRowToVisible(row)
        _=fileTable.view(atColumn:0,row:row,makeIfNecessary:true)
        if let field=creationField {window.makeFirstResponder(field)}
    }
    func cancelProjectCreation() {
        guard pendingCreation != nil else{return}
        pendingCreation=nil;creationField=nil;refreshSidebar()
    }
    func controlTextDidChange(_ notification:Notification) {
        guard notification.object as? NSTextField === creationField else{return}
        pendingCreation?.name=creationField?.stringValue ?? "";pendingCreation?.error=nil;creationField?.textColor = .labelColor
    }
    func control(_ control:NSControl,textView:NSTextView,doCommandBy selector:Selector)->Bool {
        guard control === creationField else{return false}
        if selector == #selector(NSResponder.cancelOperation(_:)) {cancelProjectCreation();window.makeFirstResponder(fileTable);return true}
        if selector == #selector(NSResponder.insertNewline(_:)) {commitProjectCreation();return true}
        return false
    }
    @discardableResult func createSidebarItem(name proposed:String,parent:URL,folder:Bool)throws->URL {
        let name=proposed.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,!name.hasPrefix("."),!name.contains("/"),!name.contains(":"),!name.contains("\n"),!name.contains("\r"),!name.contains("\0") else{throw ProjectFileError.invalidName}
        guard let project,(parent.standardizedFileURL.path == project.standardizedFileURL.path || isInsideProject(parent,root:project)),
              (try? parent.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true else{throw ProjectFileError.invalidName}
        let target=parent.appendingPathComponent(name)
        guard isInsideProject(target,root:project),!fm.fileExists(atPath:target.path),(try? fm.attributesOfItem(atPath:target.path)) == nil else{throw ProjectFileError.alreadyExists}
        if folder {try fm.createDirectory(at:target,withIntermediateDirectories:false)}
        else {try Data().write(to:target,options:.withoutOverwriting)}
        revision += 1;fingerprints=snapshot(project)
        return target
    }
    func commitProjectCreation() {
        guard var pending=pendingCreation else{return}
        pending.name=creationField?.stringValue ?? pending.name
        do {
            let url=try createSidebarItem(name:pending.name,parent:pending.parent,folder:pending.folder)
            pendingCreation=nil;creationField=nil;refreshFiles()
            if pending.folder {expandedFolders.insert(url.path);refreshSidebar(select:url);window.makeFirstResponder(fileTable)}
            else {if main == nil,url.pathExtension.lowercased() == "tex" {main=url;storeManifest()};refreshFiles();selectFile(url);window.makeFirstResponder(editor)}
        } catch {
            pending.error=error.localizedDescription;pendingCreation=pending
            refreshSidebar();focusCreationField()
            NSAccessibility.post(element:creationField ?? fileTable,notification:.announcementRequested,userInfo:[.announcement:error.localizedDescription,.priority:NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
    @objc func toggleOutline() {prefs.set(!prefs.bool(forKey:"outlineCollapsed"),forKey:"outlineCollapsed");applyOutlineVisibility()}
    func applyOutlineVisibility() {
        let collapsed=prefs.bool(forKey:"outlineCollapsed")
        outlineHeight.constant=collapsed ? 0 : 170;outlineScroll.isHidden=collapsed
        outlineButton.image=NSImage(systemSymbolName:collapsed ? "chevron.right" : "chevron.down",accessibilityDescription:nil)
        outlineButton.setAccessibilityLabel(collapsed ? "Expand outline" : "Collapse outline")
        window?.contentView?.layoutSubtreeIfNeeded()
    }
}
