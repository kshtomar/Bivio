import AppKit

func shortcutEvent(_ key:String,_ flags:NSEvent.ModifierFlags = .command,_ code:UInt16 = 11)->NSEvent {
    NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:0,context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
}
/// The menu item a key combination triggers, searched through every submenu of `menu`.
func shortcutMenuItem(_ menu:NSMenu,_ key:String,_ flags:NSEvent.ModifierFlags)->NSMenuItem? {
    for item in menu.items {
        if let sub=item.submenu,let found=shortcutMenuItem(sub,key,flags) {return found}
        if item.keyEquivalent == key && item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == flags {return item}
    }
    return nil
}

/// Brings the editor window to the front with the editor focused, as a person using Bivio has
/// it. False when macOS won't make the window key: another app holds focus or the screen is locked.
func focusEditorWindow(_ app:AppController)->Bool {
    NSApp.activate(ignoringOtherApps:true)
    app.window.makeKeyAndOrderFront(nil);app.window.makeFirstResponder(app.editor)
    return waitUntil(3,{app.window.isKeyWindow})
}

func runShortcutSettingsTests(_ app:AppController,_ t:TestReport) {
    guard waitUntil(60,{!app.isBuilding}) else {t.fail("Initial project loads");t.finish()}
    app.auto.state = .off
    app.showSettings();app.settingsTabs.selectTabViewItem(withIdentifier:"shortcuts")
    guard let controller=app.shortcutSettings,let panel=app.settingsWindow else {t.fail("Shortcuts pane exists");t.finish()}
    t.check(app.shortcutBinding("bold") == KeyBinding("b",.command) && app.shortcutBinding("italic") == KeyBinding("i",.command) && app.shortcutBinding("comment") == KeyBinding("/",.command) && app.shortcutBinding("compile") == KeyBinding("\r",.command),"Documented Overleaf defaults are enabled without configuration")
    t.check(controller.recorders.count == LatexShortcut.all.count && app.shortcutBinding("section").key.isEmpty,"Settings lists common commands; extra snippets do not claim invented standard bindings")
    t.check(app.setShortcut("bold",KeyBinding("s",.command)) != nil && app.setShortcut("bold",KeyBinding("i",.command)) != nil,"Conflicting save and italic shortcuts are rejected")
    guard let recorder=controller.recorders["bold"] else {t.fail("Bold recorder exists");t.finish()}
    recorder.start()
    t.check(panel.performKeyEquivalent(with:shortcutEvent("q",.command,12)) && recorder.recording && app.shortcutBinding("bold") == KeyBinding("b",.command),"Recording captures reserved Command-Q without quitting or replacing the old shortcut")
    _ = recorder.accept(shortcutEvent("\u{1b}",[],53))
    t.check(!recorder.recording,"Escape cancels shortcut recording")
    recorder.start();_ = panel.performKeyEquivalent(with:shortcutEvent("k",[.command,.shift],40))
    t.check(app.shortcutBinding("bold") == KeyBinding("k",[.command,.shift]) && !recorder.recording,"Recorded shortcuts persist and finish recording")
    panel.close();app.showSettings()
    t.check(app.shortcutBinding("bold") == KeyBinding("k",[.command,.shift]),"Reopening Settings retains custom bindings")
    controller.reset();panel.close();app.showEditorTab()
    // Formatting shortcuts act only while the editor window has keyboard focus (so they never edit
    // the source while Settings is in front). With focus, press them through the live menu. Without
    // it (another app in front, screen locked), check that each key resolves to the right command
    // in the live menu and run that command, and say the key press itself wasn't exercised.
    let focused=focusEditorWindow(app)
    if !focused {t.note("The editor window couldn't get keyboard focus (another app in front or the screen locked): formatting keys were resolved through the live menu and their commands run, but not pressed")}
    func press(_ key:String,_ flags:NSEvent.ModifierFlags = .command,_ code:UInt16 = 11)->Bool {
        if focused {return NSApp.mainMenu!.performKeyEquivalent(with:shortcutEvent(key,flags,code))}
        guard let item=shortcutMenuItem(NSApp.mainMenu!,key,flags),item.action == #selector(AppController.insertLatexCommand(_:)),let id=item.representedObject as? String else{return false}
        app.performLatexCommand(id);return true
    }
    let initial="Hello world\nSecond line\nThird line\n"
    app.editor.insertText(initial,replacementRange:NSRange(location:0,length:(app.editor.string as NSString).length))
    app.editor.setSelectedRange(NSRange(location:0,length:5));app.editor.undoManager?.removeAllActions();app.editor.undoManager?.beginUndoGrouping()
    let bold = press("b")
    app.editor.undoManager?.endUndoGrouping()
    t.check(bold && app.editor.string.hasPrefix("\\textbf{Hello}") && app.editor.selectedRange() == NSRange(location:8,length:5),"Command-B dispatches through the live menu and wraps the selection")
    app.editor.undoManager?.undo()
    t.check(app.editor.string == initial,"Formatting is undoable in one step")
    app.editor.setSelectedRange(NSRange(location:0,length:5))
    let italic = press("i",.command,34)
    t.check(italic && app.editor.string.hasPrefix("\\textit{Hello}"),"Command-I inserts italic LaTeX")
    _ = press("i",.command,34)
    t.check(app.editor.string == initial,"Repeating italic on the selected body removes its wrapper")
    app.editor.setSelectedRange(NSRange(location:0,length:24))
    let comment = press("/",.command,44)
    t.check(comment && app.editor.string == "% Hello world\n% Second line\nThird line\n","Command-/ comments exactly the selected source lines")
    _ = press("/",.command,44)
    t.check(app.editor.string == initial,"Commenting twice restores the original lines")
    app.editor.setSelectedRange(NSRange(location:0,length:5));app.performLatexCommand("fraction")
    t.check(app.editor.string.hasPrefix("\\frac{Hello}{denominator}"),"Extra snippets insert commands around selected text")
    app.editor.insertText("\\documentclass{article}\n\\begin{document}\nHello world\n\\end{document}\n",replacementRange:NSRange(location:0,length:(app.editor.string as NSString).length))
    let before=app.editor.string,generation=app.agentBuildGeneration
    t.check(NSApp.mainMenu!.performKeyEquivalent(with:shortcutEvent("\r",.command,36)) && waitUntil(30,{!app.isBuilding}) && app.agentBuildGeneration>generation && app.lastBuildResult?.success == true && app.editor.string == before,"Command-Enter compiles without inserting text")
    app.showSettings();app.settingsTabs.selectTabViewItem(withIdentifier:"shortcuts")
    _ = waitUntil(2,{panel.isKeyWindow})
    let allowed=app.canInsertLatexCommand
    _ = NSApp.mainMenu!.performKeyEquivalent(with:shortcutEvent("b"))
    t.check(!allowed && app.editor.string == before,"Source shortcuts do not modify the editor while Settings has focus")
    panel.contentView?.layoutSubtreeIfNeeded();capture(panel,"shortcuts-settings",t)
    panel.close();t.finish()
}

func runPackageReadingTests(_ app:AppController,_ t:TestReport) {
    guard waitUntil(60,{!app.isBuilding}) else {t.fail("Project loads");t.finish()}
    app.showPackagesTab()
    guard let browser=app.packageBrowser else {t.fail("Package browser opens");t.finish()}
    browser.search.stringValue="booktabs";browser.reload()
    guard waitUntil(10,{!browser.descriptionText.string.isEmpty}) else {t.fail("Package description appears");t.finish()}
    let original=browser.descriptionText.string,sourceFont=app.editor.font?.pointSize
    app.showSettings();app.settingsTabs.selectTabViewItem(withIdentifier:"editor")
    guard let settings=app.editorSettings else {t.fail("Reading size exists");t.finish()}
    settings.packageSizePopup.selectItem(withTitle:"24 pt");settings.packageSizeChanged()
    let font=browser.descriptionText.textStorage?.attribute(.font,at:0,effectiveRange:nil) as? NSFont
    t.check(app.packageReadingSize == 24 && font?.pointSize == 24 && browser.descriptionText.string == original,"Package reading size updates the current description without changing its content")
    t.check(app.editor.font?.pointSize == sourceFont,"Package reading size is independent of source typography")
    app.settingsWindow?.close();app.showSettings();app.settingsTabs.selectTabViewItem(withIdentifier:"editor")
    t.check(settings.packageSizePopup.titleOfSelectedItem == "24 pt" && app.packageReadingSize == 24,"Package reading size is saved and restored in Settings")
    let image=NSImage(size:NSSize(width:30,height:15))
    let rendered=describeAttributed([.text("Example "),.math("x")],images:["$x$":image],size:26)
    var attachment:NSTextAttachment?
    rendered.enumerateAttribute(.attachment,in:NSRange(location:0,length:rendered.length)){value,_,_ in if let value=value as? NSTextAttachment {attachment=value}}
    t.check(attachment?.bounds.width == 60 && attachment?.bounds.height == 30,"Rendered math examples scale with package reading size")
    app.settingsWindow?.close();app.window.makeKeyAndOrderFront(nil);capture(app.window,"packages-large-reading",t)
    app.prefs.removeObject(forKey:"packageReadingSize");browser.refreshReadingSize()
    t.check(app.packageReadingSize == 13,"Absent package preference uses the normal reading size")
    t.finish()
}
