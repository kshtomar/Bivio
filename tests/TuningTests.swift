import AppKit

/// Covers Sources/Tuning.swift: its values keep their relations, the running app uses them, the
/// README, SECURITY.md and Help text quote the current ones, and the MCP server bundled into the
/// app was built from them (scripts/build.sh writes MCP/tuning.json with --print-tuning).
func runTuningTests(_ app:AppController,_ t:TestReport) {
    do {try checkTuning(app,t)} catch {t.fail(error.localizedDescription)}
    t.finish()
}

private func checkTuning(_ app:AppController,_ t:TestReport) throws {
    t.check(Tuning.Agents.replyWait > Tuning.Agents.requestLifetime && Tuning.Editing.fontSizes.contains(Tuning.Editing.defaultFontSize)
            && Tuning.Compile.previewTimeout <= Tuning.Compile.timeout && Tuning.Packages.downloadIdleTimeout <= Tuning.Packages.downloadTotalTimeout
            && Tuning.Agents.defaultSearchResults <= Tuning.Agents.maxSearchResults && Tuning.Agents.defaultSymbolMatches <= Tuning.Agents.maxSymbolMatches,
            "Tuning values keep their relations (the MCP server waits longer than a request lives; defaults are within limits)")

    if let timer=app.pollTimer {t.check(timer.timeInterval == Tuning.Projects.externalChangeCheckInterval,"The outside-change check runs every \(Tuning.Projects.externalChangeCheckInterval) s (got \(timer.timeInterval))")}
    else {t.note("The outside-change timer isn't started in this test launch; its interval wasn't checked")}
    // Not checked here: PDFKit resets the preview's zoom range to its own defaults when a PDF loads,
    // so Tuning.Preview.zoomRange applies to the agent's set_options check but not, today, to the
    // View menu's zoom limits. That predates this file; see the commit message.
    t.check(InstallPolicy.maxPackagesPerInstall == Tuning.Packages.maxPackagesPerInstall && InstallPolicy.maxArchiveBytes == Tuning.Packages.maxArchiveBytes,
            "Package install limits come from Tuning")
    t.check(AppController.quickStartText.contains("save locally after \(Tuning.Editing.autosaveDelay) seconds"),"Help → Quick Start quotes the current autosave delay")

    // The documents quote the current values, so a change here that isn't reflected there fails.
    let repo=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    func doc(_ name:String) throws -> String {try String(contentsOf:repo.appendingPathComponent(name),encoding:.utf8)}
    let readme=try doc("README.md"),security=try doc("SECURITY.md")
    for phrase in ["Edits save after \(Tuning.Editing.autosaveDelay) seconds","time out after \(Int(Tuning.Compile.timeout)) seconds"] {
        t.check(readme.contains(phrase),"README.md says “\(phrase)”")
    }
    for phrase in ["at most \(Tuning.Packages.maxPackagesPerInstall) packages","caps requests at \(Tuning.Agents.maxRequestBytes>>20) MB",
                   "timeout plus \(Tuning.Compile.processorTimeMargin) seconds, \(Tuning.Compile.syncTeXProcessorSeconds) for SyncTeX"] {
        t.check(security.contains(phrase),"SECURITY.md says “\(phrase)”")
    }

    // The MCP server inside the app carries the same values.
    t.check((try? doc("MCP/tuning.json")) == Tuning.mcpJSON(),"MCP/tuning.json matches Sources/Tuning.swift (scripts/build.sh writes it)")
    let server=try String(contentsOf:Bundle.main.resourceURL!.appendingPathComponent("MCP/server.mjs"),encoding:.utf8)
    // esbuild may write numbers in short form (2000000 as 2e6), so compare values, not text.
    func bundled(_ key:String)->Double? {
        guard let regex=try? NSRegularExpression(pattern:"\\b\(key): ([0-9.e+]+)"),
              let match=regex.firstMatch(in:server,range:NSRange(server.startIndex...,in:server)),let range=Range(match.range(at:1),in:server) else{return nil}
        return Double(server[range])
    }
    let expected:[(String,Double)]=[("replyWaitSeconds",Tuning.Agents.replyWait),("requestLifetimeSeconds",Tuning.Agents.requestLifetime),
                                     ("maxSourceBytes",Double(Tuning.Agents.maxSourceBytes)),("maxSearchResults",Double(Tuning.Agents.maxSearchResults)),
                                     ("maxFontSize",Double(Tuning.Editing.fontSizes.upperBound))]
    let wrong=expected.filter{bundled($0.0) != $0.1}.map{"\($0.0)=\(bundled($0.0).map{String($0)} ?? "missing")"}
    t.check(wrong.isEmpty,"The MCP server bundled in the app carries Tuning's values (wrong: \(wrong))")
}
