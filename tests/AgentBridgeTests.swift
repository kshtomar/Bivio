import AppKit

/// Covers the agent bridge (Sources/AgentAPI.swift, Sources/AgentBridge.swift) and the MCP server
/// in MCP/. This side opens a fresh two-file fixture project and writes <folder>/ready; the
/// script then runs node MCP/tests/integration.mjs against the app's socket and stops the app.
func startAgentBridgeFixture(_ app: AppController, _ t: TestReport) {
    let project = t.folder.appendingPathComponent("project")
    do {
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "\\documentclass{article}\n\\begin{document}\nPineapple alpha with Unicode: café.\n\\newpage\n\\input{chapter}\n\\end{document}\n"
            .write(to: project.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Pineapple beta in the included file.\n".write(to: project.appendingPathComponent("chapter.tex"), atomically: true, encoding: .utf8)
    } catch { t.fail("Could not create the fixture project: \(error.localizedDescription)"); t.finish() }
    checkProjectSafeguards(app, t)
    app.openProject(project.appendingPathComponent("main.tex"))
    guard waitUntil(60, { !app.isBuilding && app.pdf.document != nil }) else { t.fail("Fixture project did not compile"); t.finish() }
    guard app.agentBridge != nil else { t.fail("Agent bridge did not start; pass --agent-socket with a short path"); t.finish() }
    t.pass("fixture project open and compiled; bridge listening")
    try? "ready\n".write(to: t.folder.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
}

/// One agent call, as the bridge makes it; waits for the reply.
private func agentCall(_ app: AppController, _ method: String, _ params: [String: Any]) -> Result<[String: Any], Error>? {
    var outcome: Result<[String: Any], Error>?
    app.handleAgentCall(method, params: params, expires: Date().timeIntervalSince1970 + 60) { outcome = $0 }
    _ = waitUntil(60, { outcome != nil })
    return outcome
}
private func errorCode(_ outcome: Result<[String: Any], Error>?) -> String? {
    if case .failure(let error) = outcome { return (error as? AgentError)?.code ?? "OTHER" }
    return nil
}

/// What a downloaded project, or an agent misled by text in one, must not be able to do: open a
/// runnable file, open folders the user hasn't, point the main document or a file link outside
/// the project, or send builds elsewhere through a linked build folder.
private func checkProjectSafeguards(_ app: AppController, _ t: TestReport) {
    let fm = FileManager.default
    let root = t.folder.appendingPathComponent("safeguards")
    let outside = root.appendingPathComponent("outside")
    let hostile = root.appendingPathComponent("downloaded")
    do {
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: hostile.appendingPathComponent(".bivio"), withIntermediateDirectories: true)
        try "\\documentclass{article}\\begin{document}Outside\\end{document}\n".write(to: outside.appendingPathComponent("secret.tex"), atomically: true, encoding: .utf8)
        try "\\documentclass{article}\n\\begin{document}\nDownloaded.\n\\end{document}\n".write(to: hostile.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        // A Terminal settings file: macOS opens it in Terminal (this one has no command in it).
        try "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>name</key><string>wb</string></dict></plist>".write(to: hostile.appendingPathComponent("setup.terminal"), atomically: true, encoding: .utf8)
        try #"{"main":"../outside/secret.tex"}"#.write(to: hostile.appendingPathComponent(".bivio/project.json"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: hostile.appendingPathComponent("linked.tex"), withDestinationURL: outside.appendingPathComponent("secret.tex"))
    } catch { t.fail("Could not create the safeguard fixtures: \(error.localizedDescription)"); return }

    // An agent may not open a folder the user hasn't opened without the user's OK.
    var asked: [URL] = []
    app.agentProjectApproval = { folder, answer in asked.append(folder); answer(false) }
    let declined = agentCall(app, "open_project", ["path": hostile.path])
    t.check(errorCode(declined) == "USER_DECLINED" && asked.count == 1 && app.project?.path != hostile.path, "An agent opening a folder the user hasn't opened asks first, and a no keeps it closed")
    // /etc and /var/db too: Foundation spells /private/etc as /etc, which the check must still catch.
    for forbidden in [NSHomeDirectory(), NSHomeDirectory() + "/Library/Preferences", "/System/Library", "/", "/etc", "/private/etc", "/var/db"] {
        let refused = agentCall(app, "open_project", ["path": forbidden])
        t.check(errorCode(refused) == "FOLDER_NOT_ALLOWED", "An agent can't open \(forbidden) as a project: \(String(describing: errorCode(refused)))")
    }
    let hidden = NSHomeDirectory() + "/.bivio-test-\(UUID().uuidString)"
    t.check(errorCode(agentCall(app, "create_project", ["path": hidden])) == "FOLDER_NOT_ALLOWED" && !fm.fileExists(atPath: hidden), "An agent can't create a project in a hidden home folder")
    t.check(asked.count == 1, "Forbidden folders are refused without asking the user")

    // With the user's OK it opens. The downloaded project's settings file points its main
    // document outside it, and it holds a link to an outside file: neither is used.
    app.agentProjectApproval = { _, answer in answer(true) }
    let allowed = agentCall(app, "open_project", ["path": hostile.path])
    _ = waitUntil(60, { !app.isBuilding })
    t.check(errorCode(allowed) == nil && app.project.map { Sandbox.real($0) } == Sandbox.real(hostile), "With the user's OK an agent opens the folder: \(String(describing: allowed))")
    t.check(app.main.map { Sandbox.real($0) } == Sandbox.real(hostile.appendingPathComponent("main.tex")), "A main document outside the project is ignored: \(app.main?.path ?? "none")")
    t.check(!app.files.contains { $0.lastPathComponent == "linked.tex" }, "A link to a file outside the project isn't listed or opened")
    app.agentProjectApproval = { _, answer in t.fail("A folder the user allowed shouldn't be asked about again"); answer(false) }
    t.check(errorCode(agentCall(app, "open_project", ["path": hostile.path])) == nil, "A folder the user allowed opens again without asking")
    _ = waitUntil(60, { !app.isBuilding })

    // Runnable file types don't open, whatever is in the project.
    let opened = agentCall(app, "open_external", ["session_id": app.session.uuidString, "path": "setup.terminal"])
    t.check(errorCode(opened) == "UNSAFE_FILE_TYPE", "An agent can't open a .terminal file: \(String(describing: errorCode(opened)))")

    // A build folder that is a link to somewhere else is refused; nothing is written there.
    let builds = hostile.appendingPathComponent(".bivio/builds")
    try? fm.removeItem(at: builds)
    try? fm.createSymbolicLink(at: builds, withDestinationURL: outside)
    let before = (try? fm.contentsOfDirectory(atPath: outside.path)) ?? []
    let build = agentCall(app, "compile", ["session_id": app.session.uuidString])
    _ = waitUntil(60, { !app.isBuilding })
    app.requestBuild(); _ = waitUntil(60, { !app.isBuilding })
    let after = (try? fm.contentsOfDirectory(atPath: outside.path)) ?? []
    t.check(errorCode(build) == "UNSAFE_BUILD_FOLDER" && after == before, "A linked build folder is refused and nothing is written through it: \(String(describing: errorCode(build))), \(after)")
    app.agentProjectApproval = nil
}
