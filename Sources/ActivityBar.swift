import AppKit

/// The Editor/Packages switcher down the left edge of the main window.
extension AppController {
    func makeActivityBar() -> NSView {
        // Icon only, centred in a square highlight; the name shows on hover.
        filesTab=ActivityTab(symbol:"doc.text",name:"Editor",tip:"Your files, source and PDF (⌘1)"){[weak self] in self?.showEditorTab()}
        packagesTab=ActivityTab(symbol:"shippingbox",name:"Packages",tip:"Browse, search and install LaTeX packages (⌘2)"){[weak self] in self?.showPackagesTab()}
        symbolsTab=ActivityTab(symbol:"function",name:"Symbols",tip:"Draw a symbol to find its LaTeX command (⌘3)"){[weak self] in self?.showSymbolsTab()}
        let icons=stack([filesTab,packagesTab,symbolsTab],vertical:true,spacing:6);icons.alignment = .centerX
        let line=NSBox();line.boxType = .separator
        let bar=NSView()
        for view in [icons,line] as [NSView] {bar.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        // Starts at the top: the Editor icon sits level with the pane headings beside it.
        NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalToConstant:53),
            filesTab.centerYAnchor.constraint(equalTo:bar.topAnchor,constant:headerHeight/2),icons.centerXAnchor.constraint(equalTo:bar.centerXAnchor,constant:-0.5),
            line.trailingAnchor.constraint(equalTo:bar.trailingAnchor),line.topAnchor.constraint(equalTo:bar.topAnchor),line.bottomAnchor.constraint(equalTo:bar.bottomAnchor),line.widthAnchor.constraint(equalToConstant:1)])
        activityBar=bar;updateActivityTabs()
        return bar
    }
    var packagesShown:Bool {packageBrowser?.view.isHidden == false}
    func updateActivityTabs() {
        for (tab,active) in [(filesTab!,!packagesShown && !symbolsShown),(packagesTab!,packagesShown),(symbolsTab!,symbolsShown)] {
            tab.contentTintColor=active ? .controlAccentColor : .secondaryLabelColor
            tab.isSelected=active
            tab.setAccessibilityValue(active ? "selected" : nil)
        }
    }
    /// Each option shows its own view; clicking the selected one leaves it as it is.
    @objc func showEditorTab() {hideSymbolsBrowser();if packagesShown {hidePackageBrowser()};window.makeFirstResponder(editor)}
    @objc func showPackagesTab() {if !packagesShown {showPackageBrowser()}}
}
