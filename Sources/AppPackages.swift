import AppKit

/// The main window's package features: the Install bar above the PDF, showing the Packages
/// view, installing and uninstalling, and Add to Document.
extension AppController {
    func updateInstallBar() {
        guard installBar != nil else{return}
        let installable=missingPackages.filter{$0.available}.map{$0.name}
        let unknown=missingPackages.filter{!$0.available}.map{$0.name}
        var lines:[String]=[]
        if !installable.isEmpty {lines.append("This document needs \(installable.count == 1 ? "a package that isn't" : "packages that aren't") installed: \(installable.joined(separator:", ")).")}
        if !unknown.isEmpty {lines.append("Not available in Workbench's compiler: \(unknown.joined(separator:", ")). Check the spelling.")}
        installLabel.stringValue=lines.joined(separator:" ")
        installButton.title=installable.count > 1 ? "Install \(installable.count) Packages" : "Install"
        installButton.isHidden=installable.isEmpty
        installButton.isEnabled = !isBuilding && !isInstalling
        installBar.isHidden=missingPackages.isEmpty
    }
    /// The only path that lets the compiler download: a click on Install.
    @objc func installMissingPackages() {
        guard missingPackages.contains(where:{$0.available}) else{return}
        downloadNextBuild=true
        requestBuild()
    }
    @objc func showPackageBrowser() {
        if packageBrowser == nil {
            guard let catalog else {
                status.stringValue="Package list unavailable: this copy of LaTeX Workbench is missing its catalog. Rebuild it with scripts/build.sh.";return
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
    /// Installs one package or class for the Packages window's Install button.
    func installPackage(file:String,done:@escaping (Bool,String)->Void) {
        let name=(file as NSString).deletingPathExtension
        guard !isBuilding else {done(false,"A build is running. Try again when it finishes.");return}
        guard !isInstalling else {done(false,"Another package is installing. Try again in a moment.");return}
        isInstalling=true; status.stringValue="Installing \(name)…"
        let inventory=packages!,engine=Compiler(binary:compiler.binary,cache:compiler.cache),scratch=support.appendingPathComponent("Installs")
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let before=inventory.installedFiles()
            let result=inventory.install(file:file,compiler:engine,scratch:scratch)
            let added=inventory.installedFiles().subtracting(before)
            DispatchQueue.main.async {
                guard let self=self else{return}
                self.isInstalling=false
                if let catalog=self.catalog {self.ledger.record(newFiles:added,catalog:catalog)}
                let message=result.installed ? "Installed \(name)." : "Could not install \(name). Check your internet connection and try again."
                self.status.stringValue=message
                done(result.installed,message)
                // A document waiting on this package, or edits made meanwhile, rebuild now.
                if self.buildAgain || (result.installed && self.missingPackages.contains{$0.file == file}) {self.requestBuild()}
            }
        }
    }
    /// Removes a package installed with Install (and only those). Its dependencies stay;
    /// they are listed, and can be uninstalled, on their own.
    func uninstallPackage(_ name:String)->String {
        guard !isBuilding,!isInstalling else {return "Wait for the current build or install to finish, then try again."}
        guard let files=ledger.packages[name] else {return "\(name) came with Workbench, so it can't be uninstalled."}
        packages.remove(files:files);ledger.remove(name)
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
