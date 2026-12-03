import AppKit

func runEditorSettingsTests(_ app:AppController,_ t:TestReport) {
    guard waitUntil(60,{!app.isBuilding}),let project=app.project else {t.fail("Project opens");t.finish()}
    app.showSettings();app.settingsTabs.selectTabViewItem(withIdentifier:"editor")
    guard let settings=app.editorSettings,let panel=app.settingsWindow else {t.fail("Editor Settings exists");t.finish()}
    let text=app.editor.string,revision=app.revision,dirty=app.dirty
    let selection=NSRange(location:0,length:min(5,(text as NSString).length));app.editor.setSelectedRange(selection)
    settings.fontPopup.selectItem(withTitle:"Menlo-Regular");settings.sizePopup.selectItem(withTitle:"24 pt")
    settings.schemePopup.selectItem(withTitle:"Solarized Dark");settings.spacingPopup.selectItem(at:2);settings.changed()
    let saved=EditorPreferences.load(app.prefs)
    t.check(saved.fontSize == 24 && saved.scheme == "Solarized Dark" && saved.lineHeight == 1.5,"Typography and color choices persist in preferences")
    t.check(app.editor.font?.pointSize == 24 && settings.preview.font?.pointSize == 24 && app.editor.preferences == saved,"Editor and preview use the selected settings immediately")
    if settings.fontPopup.titleOfSelectedItem == "Menlo-Regular" {t.check(app.editor.font?.fontName == "Menlo-Regular","The chosen installed font is used")}
    t.check(app.editor.string == text && app.revision == revision && app.dirty == dirty && app.editor.selectedRange() == selection,"Changing appearance preserves source, edit revision, dirty state and selection")
    let paragraph=app.editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle
    t.check(paragraph?.lineHeightMultiple == 1.5,"New typing retains the selected line spacing")
    panel.close();app.showSettings()
    t.check(settings.sizePopup.titleOfSelectedItem == "24 pt" && settings.schemePopup.titleOfSelectedItem == "Solarized Dark","Reopening Settings restores the selected controls")
    app.openProject(project);_ = waitUntil(60,{!app.isBuilding})
    t.check(app.editor.preferences == saved && EditorPreferences.load(app.prefs) == saved,"Reopening a project retains global editor preferences")
    panel.contentView?.layoutSubtreeIfNeeded()
    let area=panel.contentView!.bounds
    t.check(settings.view.frame.maxY <= area.maxY && settings.view.frame.minY >= 0,"All appearance controls fit inside Settings")
    capture(panel,"editor-settings",t);capture(app.window,"editor-solarized-dark",t)
    for scheme in EditorPreferences.schemes {
        settings.schemePopup.selectItem(withTitle:scheme);settings.changed()
        t.check(app.editor.preferences.scheme == scheme && app.editor.string == text,"Color scheme \(scheme) applies without changing text")
    }
    settings.reset()
    t.check(app.editor.preferences == EditorPreferences() && app.prefs.data(forKey:EditorPreferences.key) == nil,"Reset restores defaults and clears the saved appearance override")
    panel.close();t.finish()
}
