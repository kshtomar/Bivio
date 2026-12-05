import AppKit

/// The persistent project compiler setting in Settings: the built-in XeLaTeX, or pdfLaTeX, LuaLaTeX and
/// XeLaTeX from a TeX Live installation on this Mac. The choice belongs to the project.
extension AppController: NSMenuDelegate, NSTabViewDelegate {
    static let texLiveSite = URL(string: "https://tug.org/mactex/")!

    @objc func showSettings() {
        refreshTeXLive(); fillEngineMenu()
        if settingsWindow == nil {
            let panel = BivioSettingsWindow(contentRect:NSRect(x:0,y:0,width:580,height:710),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            panel.title="Settings"; panel.isReleasedWhenClosed=false
            let host=NSView(); panel.contentView=host
            let heading=label("Compilation",size:17,weight:.semibold)
            let row=stack([label("Project compiler",size:13),enginePopup],spacing:18)
            let note=NSTextField(wrappingLabelWithString:"Saved automatically for the current project. Your choice is kept when you reopen it.")
            note.font = .systemFont(ofSize:12);note.textColor = .secondaryLabelColor
            defaultEnginePopup.target=self;defaultEnginePopup.action=#selector(defaultEngineChosen(_:));defaultEnginePopup.autoenablesItems=false;defaultEnginePopup.menu?.delegate=self
            defaultEnginePopup.setAccessibilityLabel("Default compiler")
            defaultEnginePopup.widthAnchor.constraint(equalToConstant:168).isActive=true
            let defaultsRow=stack([label("Default compiler",size:13),defaultEnginePopup],spacing:18)
            let defaultsNote=NSTextField(wrappingLabelWithString:"The default applies to new projects. Existing projects keep their saved compiler.")
            defaultsNote.font = .systemFont(ofSize:12);defaultsNote.textColor = .secondaryLabelColor
            let appearance=EditorSettingsController(app:self);editorSettings=appearance
            let shortcuts=ShortcutSettingsController(app:self);shortcutSettings=shortcuts
            let compilation=stack([heading,defaultsRow,defaultsNote,row,note,failureStripSettings()],vertical:true,spacing:14)
            NSLayoutConstraint.activate([note.widthAnchor.constraint(equalToConstant:460),defaultsNote.widthAnchor.constraint(equalToConstant:460)])
            settingsTabs.translatesAutoresizingMaskIntoConstraints=false;host.addSubview(settingsTabs)
            for (id,title,contents) in [("compilation","Compilation",compilation),("editor","Editor",appearance.view),("shortcuts","Shortcuts",shortcuts.view)] {
                let item=NSTabViewItem(identifier:id);item.label=title
                let page=NSView();contents.translatesAutoresizingMaskIntoConstraints=false;page.addSubview(contents)
                NSLayoutConstraint.activate([contents.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:16),contents.trailingAnchor.constraint(lessThanOrEqualTo:page.trailingAnchor,constant:-16),contents.topAnchor.constraint(equalTo:page.topAnchor,constant:20),contents.bottomAnchor.constraint(lessThanOrEqualTo:page.bottomAnchor,constant:-16)])
                item.view=page;settingsTabs.addTabViewItem(item)
            }
            NSLayoutConstraint.activate([settingsTabs.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:16),settingsTabs.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-16),settingsTabs.topAnchor.constraint(equalTo:host.topAnchor,constant:16),settingsTabs.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-16)])
            settingsTabs.selectTabViewItem(withIdentifier:prefs.string(forKey:"settingsPane") ?? "compilation")
            settingsTabs.delegate=self
            settingsWindow=panel;panel.center()
        }
        fillDefaultEngineMenu();editorSettings?.sync()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func tabView(_ tabView:NSTabView,didSelect tabViewItem:NSTabViewItem?) {
        if let id=tabViewItem?.identifier as? String {prefs.set(id,forKey:"settingsPane")}
    }

    var defaultEngine:TeXEngine {prefs.string(forKey:"defaultCompiler").flatMap(TeXEngine.init(rawValue:)) ?? .builtin}
    var availableDefaultEngine:TeXEngine {defaultEngine == .builtin || texLive?.has(defaultEngine) == true ? defaultEngine : .builtin}
    func fillDefaultEngineMenu() {
        defaultEnginePopup.removeAllItems()
        for choice in TeXEngine.allCases {
            defaultEnginePopup.addItem(withTitle:choice.title)
            let item=defaultEnginePopup.lastItem!;item.representedObject=choice.rawValue
            item.isEnabled=choice == .builtin || texLive?.has(choice) == true
        }
        defaultEnginePopup.selectItem(at:TeXEngine.allCases.firstIndex(of:defaultEngine) ?? 0)
    }
    @objc func defaultEngineChosen(_ sender:NSPopUpButton) {
        guard let raw=sender.selectedItem?.representedObject as? String,let choice=TeXEngine(rawValue:raw),choice == .builtin || texLive?.has(choice) == true else {fillDefaultEngineMenu();return}
        prefs.set(choice.rawValue,forKey:"defaultCompiler")
    }

    func fillEngineMenu() {
        guard let menu = enginePopup.menu else { return }
        menu.removeAllItems()
        func add(_ choice: TeXEngine) {
            let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
            item.representedObject = choice.rawValue
            item.isEnabled = choice == .builtin || texLive?.has(choice) == true
            item.toolTip = choice == .builtin
                ? "Ships with Bivio. Installs packages on request."
                : (item.isEnabled ? "From \(texLive!.place)" : "Needs TeX Live, which wasn't found on this Mac")
            menu.addItem(item)
        }
        add(.builtin)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "TeX Live"))
        for choice in [TeXEngine.pdflatex, .lualatex, .xelatex] { add(choice) }
        menu.addItem(.separator())
        if let texLive {
            let place = NSMenuItem(title: "Using \(texLive.place)", action: nil, keyEquivalent: ""); place.isEnabled = false
            menu.addItem(place)
        } else {
            let get = NSMenuItem(title: "Get TeX Live (MacTeX)…", action: #selector(openTeXLiveSite), keyEquivalent: "")
            get.target = self; get.toolTip = "Opens tug.org/mactex. Bivio finds TeX Live once it's installed."
            menu.addItem(get)
        }
        if let index = menu.items.firstIndex(where: { ($0.representedObject as? String) == engine.rawValue }) {
            enginePopup.selectItem(at: index)
        }
    }

    /// Looks for TeX Live again each time the menu opens, so a new MacTeX shows up without a restart.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === enginePopup.menu || menu === defaultEnginePopup.menu else { return }
        refreshTeXLive()
        fillEngineMenu();fillDefaultEngineMenu()
    }

    func refreshTeXLive() {
        let found = TeXLive.find()
        guard found?.bin.path != texLive?.bin.path, !isBuilding, !isInstalling else { return }
        texLive = found; makeCompiler()
    }

    @objc func engineChosen(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let choice = TeXEngine(rawValue: raw) else { fillEngineMenu(); return }
        setEngine(choice)
    }

    /// Switches the project's engine, remembers it in the project and rebuilds.
    @discardableResult func setEngine(_ choice: TeXEngine) -> Bool {
        guard choice == .builtin || texLive?.has(choice) == true else { fillEngineMenu(); return false }
        guard choice != engine else { return true }
        engine = choice
        storeManifest(); fillEngineMenu()
        missingPackages = []; updateInstallBar()
        status.stringValue = "Compiler: \(choice.title)"
        if main != nil { requestBuild() }
        return true
    }

    @objc func openTeXLiveSite() {
        NSWorkspace.shared.open(AppController.texLiveSite)
        fillEngineMenu()
    }
}
