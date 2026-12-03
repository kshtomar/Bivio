import AppKit

/// Covers the Packages view (Sources/PackageBrowser.swift, PackageDescription.swift,
/// PackageCatalog.swift, AppPackages.swift, ActivityBar.swift): switching with the left bar,
/// search, details, the installed check, Install and Uninstall buttons (with a scratch install
/// list; nothing is installed or removed), description examples, and Add to Document.
func runPackageBrowserTests(_ app: AppController, _ t: TestReport) {
    let savedFrame=app.window.frame
    // Packages view: opens inside the main window over the editor area; search reaches packages
    // inside bundles, detail and buttons fit, Add to Document is undoable, Back returns to the editor.
    let windowsBefore=NSApp.windows.filter{$0.isVisible}.count
    app.window.setContentSize(NSSize(width:1000,height:680))
    t.check(!app.packagesShown && app.filesTab.contentTintColor == .controlAccentColor && app.filesTab.accessibilityLabel() == "Editor" && app.packagesTab.accessibilityLabel() == "Packages","Editor is the selected option at start; options are icons named for hover and VoiceOver")
    app.packagesTab.performClick(nil)
    if let browser=app.packageBrowser,let browserWindow=Optional(app.window!) {
        t.check(app.packagesShown && app.packagesTab.contentTintColor == .controlAccentColor && app.filesTab.contentTintColor != .controlAccentColor,"One click on Packages shows Packages and selects it")
        func buttons(_ view:NSView)->[NSButton] {view.subviews.flatMap{(($0 as? NSButton).map{[$0]} ?? [])+buttons($0)}}
        t.check(!buttons(browser.view).contains{$0.title.contains("Back")},"Packages has no Back button")
        browserWindow.contentView?.layoutSubtreeIfNeeded()
        t.check(NSApp.windows.filter{$0.isVisible}.count == windowsBefore && browser.view.window === app.window,"Packages opens in the main window, not a new one")
        let area=windowRect(app.splitController.view),shown=windowRect(browser.view)
        t.check(!browser.view.isHidden && abs(shown.minX-area.minX)<1 && abs(shown.width-area.width)<1 && abs(shown.height-area.height)<1,"Packages covers the editor area exactly")
        t.check(browser.results.count>3000,"Packages view lists the whole catalog before searching")
        browser.search.stringValue="longtable";browser.reload()
        t.check(browser.results.first?.file == "longtable" && browser.selectedFile == "longtable.sty" && browser.titleLabel.stringValue == "longtable","Searching longtable selects it inside the tools bundle")
        capture(browserWindow,"packages-longtable",t)
        browser.search.stringValue="coloured boxes";browser.reload()
        if let row=browser.results.firstIndex(where:{$0.package.n == "tcolorbox"}) {browser.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)}
        browserWindow.contentView?.layoutSubtreeIfNeeded()
        t.check(browser.selectedFile == "tcolorbox.sty","Search by description finds tcolorbox")
        let labels=browser.infoGrid.subviews.compactMap{($0 as? NSTextField)?.stringValue}
        t.check(labels.filter{$0 == "License"}.count == 1 && !labels.contains("Contains"),"Details show only the selected package's rows")
        let content=browserWindow.contentView!.bounds
        for b in [browser.installButton!,browser.addButton!,browser.ctanButton!] where !b.isHidden {
            let frame=b.convert(b.bounds,to:browserWindow.contentView)
            t.check(frame.maxX<=content.maxX && frame.minX>=content.width*0.25,"\(b.title) sits inside the detail pane at the minimum window size")
        }
        t.check(browser.installButton.isHidden || browser.installButton.isEnabled,"Install works from Packages without going back to the editor")
        capture(browserWindow,"packages-tcolorbox",t)
        // Uninstall shows only for packages installed with Install (tested with a scratch ledger).
        let realLedger=app.ledger
        app.ledger=InstallLedger(url:FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString).json"))
        browser.search.stringValue="booktabs";browser.reload()
        if browser.selectedFile == "booktabs.sty" && app.packages.status(of:"booktabs.sty",installed:app.packages.installedFiles()) == .installed {
            t.check(browser.uninstallButton.isHidden && !browser.titleCheck.isHidden && browser.statusIcon.isHidden,"Packages that ship with Workbench show the check beside their name and offer no Uninstall")
            browserWindow.contentView?.layoutSubtreeIfNeeded()
            let name=windowRect(browser.titleLabel),mark=windowRect(browser.titleCheck)
            t.check(mark.minX>name.maxX && mark.minX-name.maxX<14 && abs(mark.midY-name.midY)<4,"The check sits right after the package name (name \(name), check \(mark))")
            app.ledger.record(newFiles:["booktabs.sty"],catalog:app.catalog!);browser.updateStatus()
            t.check(!browser.uninstallButton.isHidden && browser.uninstallButton.isEnabled && !browser.statusLabel.stringValue.contains("by you"),"Packages installed with Install offer Uninstall, without saying who installed them")
            capture(browserWindow,"packages-uninstall",t)
        } else {t.note("booktabs not installed here; Uninstall visibility not checked")}
        try? FileManager.default.removeItem(at:app.ledger.url);app.ledger=realLedger
        // 12many: its description's maths shows as code and as compiled previews.
        browser.search.stringValue="12many";browser.reload()
        let deadline=Date().addingTimeInterval(30)
        while browser.pendingPreviews>0 && Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.1))}
        browserWindow.contentView?.layoutSubtreeIfNeeded()
        var attachments=0
        browser.descriptionText.textStorage?.enumerateAttribute(.attachment,in:NSRange(location:0,length:browser.descriptionText.textStorage!.length)){value,_,_ in if value != nil {attachments += 1}}
        let text=browser.descriptionText.string
        t.check(browser.titleCheck.isHidden && browser.statusLabel.superview?.isHidden == true && !browser.installButton.isHidden,"Packages not installed show Install and no status text or check")
        let header=browserWindow.contentView.map{allText(in:$0)} ?? ""
        t.check(!header.contains("Nothing downloads") && !header.contains("Not installed.") && !header.contains("Not in Workbench"),"No status text repeats what the check and Install button already say")
        var centred=0
        browser.descriptionText.textStorage?.enumerateAttribute(.attachment,in:NSRange(location:0,length:browser.descriptionText.textStorage!.length)){value,range,_ in
            if value != nil,(browser.descriptionText.textStorage!.attribute(.paragraphStyle,at:range.location,effectiveRange:nil) as? NSParagraphStyle)?.alignment == .center {centred += 1}
        }
        t.check(centred == 2 && !browser.descriptionText.string.contains("→"),"Each compiled example is centred beneath its centred code, with no arrow")
        t.check(attachments == 2 && text.contains("$1\\ldotp\\ldotp\u{00A0}m$") && !text.contains("$$"),"12many's maths shows as code followed by two compiled previews")
        t.check(windowRect(browser.descriptionText).height>40,"Description grows to fit its text")
        capture(browserWindow,"packages-12many",t)
        for name in ["pdfmarginpar","tblnotes"] {
            browser.search.stringValue=name;browser.reload()
            let wait=Date().addingTimeInterval(30)
            while browser.pendingPreviews>0 && Date()<wait {RunLoop.main.run(until:Date().addingTimeInterval(0.1))}
            browserWindow.contentView?.layoutSubtreeIfNeeded()
            let lines=browser.descriptionText.string.components(separatedBy:"\n")
            t.check(browser.descriptionText.string.contains("\u{202F}\\") && !lines.contains{$0.hasPrefix("\u{202F}\\") && $0.hasSuffix("\u{202F}")},"\(name): commands with nothing to show stay inline in the sentence")
            capture(browserWindow,"packages-\(name)",t)
        }
        let before=app.editor.string
        let added=app.addPackageToDocument("tcolorbox")
        if added.hasPrefix("Added") {
            t.check(app.editor.string.components(separatedBy:"\\usepackage{tcolorbox}").count == 2,"Add to Document inserts one \\usepackage line")
            t.check(app.addPackageToDocument("tcolorbox").contains("already"),"Adding the same package twice is refused")
            app.editor.undoManager?.undo()
            t.check(app.editor.string == before,"Add to Document can be undone")
        } else {
            t.note("Add to Document not exercised: \(added)")
        }
        // Install and Uninstall a package the bundle doesn't have, from the Packages view (uses CTAN).
        browser.search.stringValue="fixdif";browser.reload()
        browserWindow.contentView?.layoutSubtreeIfNeeded()
        t.check(browser.selectedFile == "fixdif.sty" && !browser.installButton.isHidden && browser.installButton.isEnabled && browser.statusLabel.superview?.isHidden == true,"A package the built-in bundle lacks offers Install, with no warning")
        browser.installPressed()
        let installed=waitUntil(120,{!app.isInstalling})
        browserWindow.contentView?.layoutSubtreeIfNeeded()
        t.check(installed && !browser.titleCheck.isHidden && browser.installButton.isHidden && browser.messageLabel.stringValue == "Installed fixdif.","Install brings it in from CTAN and shows the check: \(browser.messageLabel.stringValue)")
        t.check(!browser.uninstallButton.isHidden && app.ledger.contains("fixdif"),"A package installed from CTAN can be uninstalled")
        capture(browserWindow,"packages-installed-from-ctan",t)
        _=waitUntil(60,{!app.isBuilding})   // Add to Document's edits rebuild after the install
        browser.uninstallPressed()
        t.check(browser.titleCheck.isHidden && !browser.installButton.isHidden && !app.packages.installedFiles().contains("fixdif.sty"),"Uninstall removes it again: \(browser.messageLabel.stringValue)")
        app.packagesTab.performClick(nil)
        t.check(!browser.view.isHidden,"Clicking Packages while it is selected keeps Packages")
        capture(app.window,"editor-packages-bar-packages",t)
        app.filesTab.performClick(nil)
        t.check(browser.view.isHidden && app.filesTab.contentTintColor == .controlAccentColor && app.window.firstResponder === app.editor,"One click on Editor returns to the editor with the source focused")
        app.filesTab.performClick(nil)
        t.check(browser.view.isHidden,"Clicking Editor while it is selected keeps the editor")
        capture(app.window,"editor-packages-bar-editor",t)
        app.window.setFrame(savedFrame,display:true)
    }
    t.finish()
}
