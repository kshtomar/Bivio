import AppKit

/// The main window's package features: the Install bar above the PDF, showing the Packages
/// view, installing and uninstalling, and Add to Document.
extension AppController {
    func updateInstallBar() {
        guard installBar != nil else{return}
        let available=missingPackages.filter{$0.available},installable=available.map{$0.name}
        let unknown=missingPackages.filter{!$0.available}.map{$0.name}
        // "a package", "fonts", "packages and fonts": what the list holds, in that order.
        let kinds:[(MissingPackage.Kind,String)]=[(.package,"package"),(.font,"font"),(.file,"file")]
        let present=kinds.filter{kind in available.contains{$0.kind == kind.0}}
        let what=present.count == 1 && installable.count == 1 ? "a \(present[0].1) that isn't" : present.map{$0.1+"s"}.joined(separator:" and ")+" that aren't"
        var lines:[String]=[]
        if !installable.isEmpty {lines.append("This document needs \(what) installed: \(installable.joined(separator:", ")).")}
        if !unknown.isEmpty {lines.append("No package called \(unknown.joined(separator:", ")) exists. Check the spelling.")}
        installLabel.stringValue=lines.joined(separator:" ")
        let noun=present.count == 1 ? present[0].1.capitalized+"s" : "Files"
        installButton.title=installable.count > 1 ? "Install \(installable.count) \(noun)" : "Install"
        installButton.isHidden=installable.isEmpty
        installButton.isEnabled = !isBuilding && !isInstalling
        installBar.isHidden=missingPackages.isEmpty
        updateFailureStrip()   // the Install bar explains a failure the packages cause; one bar at a time
    }
    /// The only path that lets the compiler download: a click on Install. Packages and fonts the
    /// bundle has download during the next build; other packages are installed from CTAN first.
    @objc func installMissingPackages() {
        guard missingPackages.contains(where:{$0.available}) else{return}
        let offered=packages.offeredFiles()
        let fromCTAN=missingPackages.filter{$0.available && (!offered.contains($0.file) || engine != .builtin)}.map{$0.file}
        guard !fromCTAN.isEmpty else {downloadNextBuild=true;requestBuild();return}
        installFiles(fromCTAN) { [weak self] _ in self?.downloadNextBuild=true;self?.requestBuild() }
    }
    /// Installs files one after another (the Install bar's list), then calls done with the last message.
    func installFiles(_ files:[String],done:@escaping (String)->Void) {
        var remaining=files,last=""
        func next() {
            guard !remaining.isEmpty else {done(last);return}
            installPackage(file:remaining.removeFirst()) { _,message in last=message;next() }
        }
        next()
    }
    @objc func showPackageBrowser() {
        symbolsBrowser?.view.isHidden=true
        if packageBrowser == nil {
            guard let catalog else {
                status.stringValue="Package list unavailable: this copy of Bivio is missing its catalog. Rebuild it with scripts/build.sh.";return
            }
            let browser=PackageBrowserController(app:self,catalog:catalog);packageBrowser=browser
            // Sits over the editor and preview in this window; the bottom bar stays visible.
            let view=browser.view!,area=splitController.view
            window.contentView!.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:area.leadingAnchor),view.trailingAnchor.constraint(equalTo:area.trailingAnchor),view.topAnchor.constraint(equalTo:area.topAnchor),view.bottomAnchor.constraint(equalTo:area.bottomAnchor)])
        }
        packageBrowser?.view.isHidden=false;packageBrowser?.refresh();packageBrowser?.focus();updateActivityTabs()
    }
    @objc func hidePackageBrowser() {
        packageBrowser?.view.isHidden=true;updateActivityTabs()
        window.makeFirstResponder(editor)
    }
    /// Installs one package or class, with what it needs (see PackageInstaller). progress gets
    /// each step's status line; done gets whether it worked and the message to show.
    func installPackage(file:String,progress:((String)->Void)? = nil,done:@escaping (Bool,String)->Void) {
        let name=(file as NSString).deletingPathExtension
        guard !isBuilding else {done(false,"A build is running. Try again when it finishes.");return}
        guard !isInstalling else {done(false,"Another package is installing. Try again in a moment.");return}
        guard let catalog else {done(false,"This copy of Bivio is missing its package list. Rebuild it with scripts/build.sh.");return}
        isInstalling=true; status.stringValue="Installing \(name)…"
        let inventory=packages!
        let installer=PackageInstaller(catalog:catalog,inventory:inventory,compiler:compiler.copy(),scratch:support.appendingPathComponent("Installs"))
        installer.progress={ [weak self] line in DispatchQueue.main.async { self?.status.stringValue=line;progress?(line) } }
        WorkQueues.packages.async { [weak self] in
            let before=inventory.installedFiles()
            let outcome=installer.install(file:file)
            let cached=inventory.installedFiles().subtracting(before).subtracting(outcome.added.flatMap(\.files))
            DispatchQueue.main.async {
                guard let self=self else{return}
                self.isInstalling=false
                for package in outcome.added {self.ledger.record(package:package.name,files:package.files)}
                self.ledger.record(newFiles:cached,catalog:catalog)
                self.engineNotes[file]=outcome.note
                self.status.stringValue=outcome.message
                done(outcome.ok,outcome.message)
                // A document waiting on this package, or edits made meanwhile, rebuild now.
                if self.buildAgain || (outcome.ok && self.missingPackages.contains{$0.file == file}) {self.requestBuild()}
            }
        }
    }
    /// Removes a package installed with Install (and only those). Its dependencies stay;
    /// they are listed, and can be uninstalled, on their own.
    func uninstallPackage(_ name:String)->String {
        guard !isBuilding,!isInstalling else {return "Wait for the current build or install to finish, then try again."}
        guard ledger.contains(name) else {return "\(name) came with Bivio, so it can't be uninstalled."}
        // Files another installed package also lists stay.
        packages.remove(files:ledger.filesOnlyIn(name));ledger.remove(name)
        engineNotes=engineNotes.filter{catalog?.owner(of:$0.key) != name}
        let message="Uninstalled \(name). Documents that load it will offer to install it again."
        status.stringValue=message
        return message
    }
    /// Inserts \usepackage{name} after the open document's last \usepackage line. Undoable.
    func addPackageToDocument(_ name:String)->String {
        guard let current=current,current.pathExtension.lowercased() == "tex" else {return "Open a .tex file in the main window first."}
        let text=editor.string as NSString
        let docClass=text.range(of:"\\documentclass"),begin=text.range(of:"\\begin{document}")
        guard docClass.location != NSNotFound,begin.location != NSNotFound,begin.location>docClass.location else {
            return "\(current.lastPathComponent) has no preamble. Open your main document (the file with \\documentclass) and try again."
        }
        let preamble=text.substring(to:begin.location)
        if requestedFiles(in:preamble).contains(where:{$0.0 == name}) {return "\\usepackage{\(name)} is already in \(current.lastPathComponent)."}
        let lines=try! NSRegularExpression(pattern:#"^[ \t]*\\usepackage\b.*$"#,options:.anchorsMatchLines)
        let insertAt:Int
        if let last=lines.matches(in:preamble,range:NSRange(location:0,length:(preamble as NSString).length)).last {insertAt=NSMaxRange(last.range)}
        else {let line=text.lineRange(for:docClass);insertAt=NSMaxRange(line)-(text.substring(with:line).hasSuffix("\n") ? 1 : 0)}
        window.makeFirstResponder(editor)
        editor.insertText("\n\\usepackage{\(name)}",replacementRange:NSRange(location:insertAt,length:0))
        editor.scrollRangeToVisible(editor.selectedRange())
        return "Added \\usepackage{\(name)} to \(current.lastPathComponent)."
    }
}
