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
    app.openProject(project.appendingPathComponent("main.tex"))
    guard waitUntil(60, { !app.isBuilding && app.pdf.document != nil }) else { t.fail("Fixture project did not compile"); t.finish() }
    guard app.agentBridge != nil else { t.fail("Agent bridge did not start; pass --agent-socket with a short path"); t.finish() }
    t.pass("fixture project open and compiled; bridge listening")
    try? "ready\n".write(to: t.folder.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
}
