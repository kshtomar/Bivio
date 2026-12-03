import AppKit

/// Covers the Install bar (Sources/AppPackages.swift, with Sources/Packages.swift's missing
/// list): hidden when nothing is missing, inside the preview above a usable PDF, counting the
/// installable packages, and calling out misspelt names. It never clicks Install.
func runInstallBarTests(_ app: AppController, _ t: TestReport) {
    // Install bar: shown only for missing packages, inside the preview, never squeezing the PDF away.
    let savedMissing=app.missingPackages,savedFrame=app.window.frame
    t.check(app.installBar.isHidden == savedMissing.isEmpty,"Install bar is hidden when nothing is missing")
    app.missingPackages=[MissingPackage(name:"enumitem",file:"enumitem.sty",available:true),MissingPackage(name:"siunitx",file:"siunitx.sty",available:true),MissingPackage(name:"enumitm",file:"enumitm.sty",available:false)]
    for name in ["install-bar"] {
        app.updateInstallBar()
        app.window.setContentSize(NSSize(width:1000,height:680));app.window.contentView?.layoutSubtreeIfNeeded()
        let bar=windowRect(app.installBar),pdf=windowRect(app.pdf),button=windowRect(app.installButton),pane=windowRect(app.pdf.superview!)
        t.check(!app.installBar.isHidden && bar.height>20 && pdf.height>200,"Install bar shows above a usable PDF (\(name))")
        t.check(bar.minX>=pane.minX-1 && bar.maxX<=pane.maxX+1 && button.maxX<=pane.maxX,"Install bar and button stay inside the preview pane (\(name))")
        t.check(app.installButton.title == "Install 2 Packages" && app.installButton.isEnabled,"Install button counts installable packages and is ready to click (\(name))")
        t.check(app.installLabel.stringValue.contains("enumitm") && app.installLabel.stringValue.contains("spelling"),"Misspelt package is called out (\(name))")
        capture(app.window,name,t)
    }
    app.missingPackages=savedMissing;app.updateInstallBar();app.window.setFrame(savedFrame,display:true)
    t.finish()
}
