import AppKit

/// Covers the main window's layout (Sources/App.swift, Sources/Layout.swift, Sources/Editor.swift,
/// Sources/ActivityBar.swift): panes at several sizes and on every display, the Editor/Packages
/// bar, aligned header lines, the line-number gutter, and dark mode.
func runWindowLayoutTests(_ app: AppController, _ t: TestReport) {
    func inspect(_ size:NSSize,_ log:Bool){
        app.window.setContentSize(size)
        if app.logBox.isHidden == log {app.toggleLog()}
        app.window.contentView?.layoutSubtreeIfNeeded()
        let area=app.window.contentView!.bounds
        let table=windowRect(app.fileTable.enclosingScrollView!), edit=windowRect(app.editorScroll), pdf=windowRect(app.pdf)
        t.note("size \(size.width)x\(size.height), log \(log); content=\(area); files=\(table); editor=\(edit); pdf=\(pdf)")
        let strip=windowRect(app.activityBar)
        t.check(strip.minX < 1 && strip.width <= 54 && abs(strip.height-area.height) < 2,"Editor/Packages bar runs down the left edge")
        let icon=windowRect(app.filesTab)
        t.check(abs(icon.midX-(strip.minX+(strip.width-1)/2)) < 1.5 && abs(icon.width-icon.height) < 1,"Option icons sit centred in square highlights (icon \(icon), bar \(strip))")
        t.check(table.minX >= strip.maxX-1 && table.minX < strip.maxX+20,"Sidebar starts right after the Editor/Packages bar")
        // The lines under the Files, editor and preview headers sit at one height.
        let filesTop=windowRect(app.fileTable.enclosingScrollView!).maxY,editTop=windowRect(app.editorScroll).maxY,pdfTop=windowRect(app.pdf.superview!).maxY
        t.check(abs(filesTop-editTop) < 2 && abs(editTop-pdfTop) < 2,"Files, editor and preview headers end at the same line (\(Int(filesTop)), \(Int(editTop)), \(Int(pdfTop)))")
        let tab=windowRect(app.filesTab),headingMid=filesTop+1+app.headerHeight/2
        t.check(abs(tab.midY-headingMid) < 1.5 && strip.maxY-tab.maxY < 8,"Editor icon is level with the pane headings, with no empty band above it (\(tab), heading middle \(headingMid))")
        t.check(table.width>=150 && table.width<=340,"Sidebar width is usable")
        let gutterRect=windowRect(app.lineRuler)
        t.check(gutterRect.minX>=table.maxX-2 && gutterRect.minX-table.maxX<5 && abs(edit.minX-gutterRect.maxX)<2,"Only the dedicated left gutter separates the sidebar and editable source")
        t.check(pdf.maxX<=area.maxX+2 && pdf.minX>edit.minX,"Preview stays inside the window")
        t.check(edit.height>200 && pdf.height>200,"Editor and preview retain usable heights")
        capture(app.window,"window-\(Int(size.width))x\(Int(size.height))-log-\(log)",t)
        let c=app.fileTable.tableColumns[0]
        t.check(abs(c.width-app.fileTable.bounds.width)<30,"File column fills its table instead of truncating labels prematurely")

    }
    inspect(NSSize(width:1440,height:900),false)
    inspect(NSSize(width:1000,height:680),false)
    inspect(NSSize(width:1000,height:680),true)
    inspect(NSSize(width:1440,height:900),true)
    inspect(NSSize(width:1440,height:900),false)
    let clip=app.editorScroll.contentView
    t.check(abs(clip.bounds.origin.x)<1,"Source never scrolls horizontally under its line-number gutter")
    let original=app.editor.string
    app.setEditor("first\nsecond\nthird")
    app.window.contentView?.layoutSubtreeIfNeeded()
    app.editorScroll.contentView.scroll(to:.zero)
    var labels=app.lineRuler.visibleLabels()
    t.check(labels.map{$0.number} == [1,2,3],"No phantom EOF line without a trailing newline")
    t.check(zip(labels,labels.dropFirst()).allSatisfy{$0.0.y < $0.1.y},"Gutter labels are ordered without overlapping")
    app.setEditor("first\nsecond\nthird\n")
    labels=app.lineRuler.visibleLabels()
    t.check(labels.map{$0.number} == [1,2,3,4],"A real trailing empty line gets exactly one number")
    app.setEditor(String(repeating:"long wrapped text ",count:30)+"\nnext source line")
    labels=app.lineRuler.visibleLabels()
    t.check(labels.map{$0.number} == [1,2],"Wrapped visual lines do not invent extra source line numbers")
    t.check(labels.count == 2 && labels[1].y-labels[0].y > 25,"Wrapped source line advances the next gutter label correctly")
    app.setEditor(original);app.updateOutline()
    app.window.contentView?.layoutSubtreeIfNeeded()
    let start=app.editor.convert(app.editor.textContainerOrigin,to:app.window.contentView)
    let clipRect=app.editorScroll.contentView.convert(app.editorScroll.contentView.bounds,to:app.window.contentView)
    let gutter=app.lineRuler.convert(app.lineRuler.bounds,to:app.window.contentView)
    t.check(clipRect.minX >= gutter.maxX && start.x >= clipRect.minX,"The first source characters remain visible after wrapping and navigation")
    if let layout=app.editor.layoutManager,let container=app.editor.textContainer {
        layout.ensureLayout(for:container)
        let glyph=layout.boundingRect(forGlyphRange:NSRange(location:0,length:1),in:container)
        let origin=app.editor.textContainerOrigin
        let click=NSPoint(x:origin.x+glyph.minX+0.1,y:origin.y+glyph.midY)
        t.check(app.editor.characterIndexForInsertion(at:click) == 0,"Clicking the first visible glyph places the caret at the first character")
    }
    let oldFrame=app.window.frame
    for (index,screen) in NSScreen.screens.enumerated() {
        let frame=screen.visibleFrame
        app.window.setFrameOrigin(NSPoint(x:frame.minX+20,y:frame.minY+max(20,frame.height-960)))
        inspect(NSSize(width:min(1440,frame.width-40),height:min(900,frame.height-65)),false)
        capture(app.window,"display-\(index)-\(screen.localizedName)",t)
        let left=app.lineRuler.convert(app.lineRuler.bounds,to:app.window.contentView)
        let source=app.editorScroll.convert(app.editorScroll.bounds,to:app.window.contentView)
        t.check(source.minX>=left.maxX,"Source stays to the right of gutter on display \(screen.localizedName)")
    }
    app.window.setFrame(oldFrame,display:true)
    let oldAppearance=app.window.appearance
    app.window.appearance=NSAppearance(named:.darkAqua)
    capture(app.window,"window-dark",t)
    app.window.appearance=oldAppearance
    capture(app.window,"window-light-final",t)
    let editRect=app.editorScroll.bounds
    t.check(editRect.width>300,"Editor uses the available source pane width")
    let viewMenu=NSApp.mainMenu?.items.first(where:{$0.title == "View"})?.submenu
    func invoke(_ title:String) {
        guard let item=viewMenu?.items.first(where:{$0.title == title}),let action=item.action else {t.fail("Missing View menu item: \(title)");return}
        t.check(NSApp.sendAction(action,to:item.target,from:item),"View → \(title) dispatches its action")
    }
    t.check(!app.prefs.bool(forKey:"showPageNumber") && app.pageIndicator.isHidden && app.pageNumberMenuItem.state == .off,"Page badge is off by default")
    guard waitUntil(30,{app.pdf.document != nil && !app.isBuilding}) else{t.fail("No PDF available for preview menu checks");t.finish()}
    let originalPDF=app.lastGoodPDF.flatMap{try? Data(contentsOf:$0)}
    invoke("Show Page Number");app.window.contentView?.layoutSubtreeIfNeeded()
    t.check(!app.pageIndicator.isHidden && app.pageNumberMenuItem.state == .on && app.prefs.bool(forKey:"showPageNumber"),"View menu enables the page badge and saves its checked state")
    let badge=windowRect(app.pageIndicator),preview=windowRect(app.pdf)
    t.check(preview.contains(badge) && abs(badge.midX-preview.midX)<2 && badge.minY>preview.minY,"Page badge floats inside the bottom of the PDF preview")
    t.check(app.pageIndicator.hitTest(.zero) == nil,"Page badge lets PDF clicks pass through")
    capture(app.window,"page-badge-enabled",t)
    invoke("Show Page Number")
    t.check(app.pageIndicator.isHidden && app.pageNumberMenuItem.state == .off,"View menu hides the page badge again")
    let initialScale=app.pdf.scaleFactor
    invoke("Zoom In")
    t.check(!app.zoomFit && app.pdf.scaleFactor>initialScale,"View Zoom In enlarges the PDF")
    let enlarged=app.pdf.scaleFactor
    invoke("Zoom Out")
    t.check(app.pdf.scaleFactor<enlarged,"View Zoom Out reduces the PDF")
    invoke("Fit PDF to Window")
    t.check(app.zoomFit && app.pdf.autoScales,"View Fit PDF to Window restores automatic fitting")
    let wasVisible=app.logVisible
    invoke("Build Log")
    t.check(app.logVisible != wasVisible && app.logMenuItem.state == (app.logVisible ? .on : .off),"View Build Log toggles the panel and its checkmark")
    invoke("Build Log")
    t.check(app.lastGoodPDF.flatMap{try? Data(contentsOf:$0)} == originalPDF,"Preview overlays and view controls do not alter the PDF file")
    func buttons(_ view:NSView)->[NSButton] {((view as? NSButton).map{[$0]} ?? []) + view.subviews.flatMap{buttons($0)}}
    t.check(!buttons(app.window.contentView!).contains{["Export PDF","Fit","Build Log","+","−"].contains($0.title)},"Preview footer buttons have been removed from the window")
    t.finish()
}
