import AppKit

/// Covers Sources/CompilerMenu.swift and the project's engine setting: the Compiler menu in the
/// Settings, TeX Live choices off (with a way to get TeX Live) when none is found, switching to a
/// TeX Live engine (a stand-in here) and back, and the choice staying with the project.
func runCompilerMenuTests(_ app: AppController, _ t: TestReport) {
    let fm = FileManager.default
    guard waitUntil(60, { !app.isBuilding && app.lastGoodPDF != nil }), let project = app.project else {
        t.fail("The starting project did not compile"); t.finish()
    }
    app.window.contentView?.layoutSubtreeIfNeeded()
    let popup = app.enginePopup
    t.check(popup.window == nil, "Compiler selection is absent from the editor toolbar")
    let settingsItem=NSApp.mainMenu?.items.first?.submenu?.items.first{$0.action == #selector(AppController.showSettings)}
    t.check(settingsItem?.keyEquivalent == ",", "Settings is available in the app menu with Command-comma")
    app.showSettings()
    t.check(popup.window === app.settingsWindow && app.settingsWindow?.isVisible == true, "Compiler selection lives in Settings")
    capture(app.settingsWindow!, "compiler-settings", t)
    app.settingsWindow?.close();app.showSettings()
    t.check(popup.window === app.settingsWindow && app.settingsWindow?.isVisible == true, "Settings can be closed and reopened without duplicating its controls")
    t.check(popup.titleOfSelectedItem == "XeLaTeX (built-in)" && app.engine == .builtin, "Projects start on the built-in compiler")

    // No TeX Live: its engines are listed but off, with a way to get it.
    setenv("WORKBENCH_TEXLIVE_BIN", t.folder.appendingPathComponent("no-texlive").path, 1)
    app.menuNeedsUpdate(popup.menu!)
    let titles = popup.itemArray.map(\.title)
    let off = popup.itemArray.filter { ["pdfLaTeX", "LuaLaTeX", "XeLaTeX (TeX Live)"].contains($0.title) }.allSatisfy { !$0.isEnabled }
    t.check(app.texLive == nil && off && titles.contains("Get TeX Live (MacTeX)…"), "Without TeX Live its engines are shown but off, with Get TeX Live: \(titles)")
    t.check(!app.setEngine(.lualatex) && app.engine == .builtin, "A TeX Live engine can't be chosen without TeX Live")

    // A (stand-in) TeX Live: choose pdfLaTeX; the project builds with it and remembers it.
    let pdf = t.folder.appendingPathComponent("sample.pdf")
    try? fm.removeItem(at: pdf); try? fm.copyItem(at: app.lastGoodPDF!, to: pdf)
    guard let live = try? makeFakeTeXLive(in: t.folder, pdf: pdf) else { t.fail("Could not make the stand-in TeX Live"); t.finish() }
    setenv("WORKBENCH_TEXLIVE_BIN", live.bin.path, 1)
    app.menuNeedsUpdate(popup.menu!)
    let on = popup.itemArray.filter { ["pdfLaTeX", "LuaLaTeX", "XeLaTeX (TeX Live)"].contains($0.title) }.allSatisfy { $0.isEnabled }
    t.check(app.texLive?.bin.path == live.bin.path && on && popup.itemArray.contains { $0.title == "Using \(live.bin.path)" }, "Found TeX Live turns its engines on and says where it is")
    app.fillDefaultEngineMenu()
    app.defaultEnginePopup.selectItem(withTitle:"LuaLaTeX");app.defaultEngineChosen(app.defaultEnginePopup)
    t.check(app.defaultEngine == .lualatex && app.engine == .builtin,"Default compiler is saved without changing the current project")
    let fresh=t.folder.appendingPathComponent("new-default-project")
    try? fm.createDirectory(at:fresh,withIntermediateDirectories:true)
    try? AppController.starter.write(to:fresh.appendingPathComponent("main.tex"),atomically:true,encoding:.utf8)
    app.openProject(fresh);_ = waitUntil(30,{!app.isBuilding})
    t.check(app.engine == .lualatex,"A new project uses the selected default compiler")
    app.openProject(project);_ = waitUntil(30,{!app.isBuilding})
    t.check(app.engine == .builtin,"An existing project keeps its explicit compiler despite a new default")
    app.defaultEnginePopup.selectItem(withTitle:"XeLaTeX (built-in)");app.defaultEngineChosen(app.defaultEnginePopup)
    app.lastGoodPDF = nil
    t.check(app.setEngine(.pdflatex), "pdfLaTeX can be chosen")
    let built = waitUntil(30, { !app.isBuilding && app.lastGoodPDF != nil })
    let builds = project.appendingPathComponent(".workbench/builds")
    let calls = ((try? fm.contentsOfDirectory(at: builds, includingPropertiesForKeys: nil)) ?? []).compactMap { try? String(contentsOf: $0.appendingPathComponent("calls.txt"), encoding: .utf8) }.joined()
    t.check(built && calls.contains("latexmk") && popup.titleOfSelectedItem == "pdfLaTeX", "Choosing pdfLaTeX rebuilds the project with TeX Live: \(calls)")
    let manifest = { (try? String(contentsOf: project.appendingPathComponent(".workbench/project.json"), encoding: .utf8)) ?? "" }
    t.check(manifest().contains("\"engine\" : \"pdflatex\""), "The project remembers its compiler: \(manifest())")
    capture(app.settingsWindow!, "compiler-pdflatex", t)

    app.openProject(project)
    t.check(app.engine == .pdflatex && popup.titleOfSelectedItem == "pdfLaTeX", "Reopening the project keeps pdfLaTeX")
    _ = waitUntil(30, { !app.isBuilding })

    // Back to the built-in compiler.
    app.lastGoodPDF = nil
    t.check(app.setEngine(.builtin) && waitUntil(60, { !app.isBuilding && app.lastGoodPDF != nil }), "Switching back to the built-in compiler builds again")
    t.check(manifest().contains("\"engine\" : \"builtin\"") && popup.titleOfSelectedItem == "XeLaTeX (built-in)", "The built-in project override is saved explicitly")
    unsetenv("WORKBENCH_TEXLIVE_BIN")
    t.finish()
}
