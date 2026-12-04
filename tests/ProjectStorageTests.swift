import Foundation

func runProjectStorageTests(_ t: TestReport) throws {
    let fm = FileManager.default
    try checkEarlierAppIDMigration(t)
    let root = t.folder.appendingPathComponent("legacy-project")
    let old = root.appendingPathComponent(".folio")
    let new = root.appendingPathComponent(".bivio")
    try fm.createDirectory(at: old.appendingPathComponent("backups/sections"), withIntermediateDirectories: true)
    let manifest = "{\"main\":\"chapter.tex\",\"engine\":\"pdflatex\"}"
    try manifest.write(to: old.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
    try "recovery".write(to: old.appendingPathComponent("backups/sections/chapter.tex"), atomically: true, encoding: .utf8)
    try "source".write(to: root.appendingPathComponent("chapter.tex"), atomically: true, encoding: .utf8)
    try migrateProjectStorage(in: root)
    try require(try String(contentsOf: new.appendingPathComponent("project.json"), encoding: .utf8) == manifest, "Manifest changed during migration")
    try require(try String(contentsOf: new.appendingPathComponent("backups/sections/chapter.tex"), encoding: .utf8) == "recovery", "Recovery file lost")
    try require(try String(contentsOf: root.appendingPathComponent("chapter.tex"), encoding: .utf8) == "source", "Source changed")
    try require(!fm.fileExists(atPath: old.path), "Legacy metadata remains after migration")
    try migrateProjectStorage(in: root)
    t.pass("Legacy main document, engine and nested recovery files migrate without changing source; reopening is idempotent")

    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try manifest.write(to: old.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
    try "extra".write(to: old.appendingPathComponent("extra.txt"), atomically: true, encoding: .utf8)
    try migrateProjectStorage(in: root)
    try require(!fm.fileExists(atPath: old.path) && fm.fileExists(atPath: new.appendingPathComponent("extra.txt").path), "Compatible metadata did not merge")
    t.pass("Existing new metadata merges with legacy data without losing identical or distinct files")

    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try "conflict".write(to: old.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
    var rejected = false
    do { try migrateProjectStorage(in: root) } catch { rejected = true }
    try require(rejected, "Conflicting metadata accepted")
    try require(try String(contentsOf: old.appendingPathComponent("project.json"), encoding: .utf8) == "conflict", "Legacy conflict changed")
    try require(try String(contentsOf: new.appendingPathComponent("project.json"), encoding: .utf8) == manifest, "Current manifest overwritten")
    t.pass("Conflicting manifests are rejected without overwriting either version")

    try fm.removeItem(at: old)
    try fm.createSymbolicLink(at: old, withDestinationURL: new)
    rejected = false
    do { try migrateProjectStorage(in: root) } catch { rejected = true }
    try require(rejected, "Symbolic link accepted as legacy metadata")
    t.pass("Metadata symbolic links are rejected without following or deleting their targets")

    // A LaTeX Workbench project: its .workbench folder becomes .bivio.
    let renamed = t.folder.appendingPathComponent("workbench-project")
    let workbench = renamed.appendingPathComponent(".workbench"), bivio = renamed.appendingPathComponent(".bivio")
    try fm.createDirectory(at: workbench.appendingPathComponent("backups"), withIntermediateDirectories: true)
    try manifest.write(to: workbench.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
    try "recovery".write(to: workbench.appendingPathComponent("backups/main.tex"), atomically: true, encoding: .utf8)
    try migrateProjectStorage(in: renamed)
    try require(!fm.fileExists(atPath: workbench.path) && (try String(contentsOf: bivio.appendingPathComponent("project.json"), encoding: .utf8)) == manifest
                && (try String(contentsOf: bivio.appendingPathComponent("backups/main.tex"), encoding: .utf8)) == "recovery", "A .workbench folder should become .bivio intact")
    t.pass("A LaTeX Workbench project's .workbench data migrates to .bivio")

    // The renamed app's support folder and settings, in scratch folders and a scratch settings store.
    let oldSupport = t.folder.appendingPathComponent("support/LaTeX Workbench"), newSupport = t.folder.appendingPathComponent("support/Bivio")
    try fm.createDirectory(at: oldSupport.appendingPathComponent("Packages"), withIntermediateDirectories: true)
    try "pkg".write(to: oldSupport.appendingPathComponent("Packages/fixdif.sty"), atomically: true, encoding: .utf8)
    let suite = "bivio.migration.test.\(UUID().uuidString)"
    guard let prefs = UserDefaults(suiteName: suite) else { throw NSError(domain: "test", code: 1) }
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set("Menlo", forKey: "fontName")
    let oldSettings: [String: Any] = ["fontName": "Monaco", "auto": false, "lastProject": oldSupport.path + "/Projects/Welcome", "trustedProjects": [oldSupport.path + "/Projects/Welcome", "/elsewhere"]]
    migrateRenamedApp(oldSupport: oldSupport, newSupport: newSupport, oldSettings: oldSettings, prefs: prefs)
    try require(!fm.fileExists(atPath: oldSupport.path) && (try String(contentsOf: newSupport.appendingPathComponent("Packages/fixdif.sty"), encoding: .utf8)) == "pkg", "The old support folder should move intact")
    try require(prefs.string(forKey: "fontName") == "Menlo" && prefs.object(forKey: "auto") as? Bool == false, "Old settings should be copied without replacing Bivio's own")
    try require(prefs.string(forKey: "lastProject") == newSupport.path + "/Projects/Welcome" && prefs.stringArray(forKey: "trustedProjects") == [newSupport.path + "/Projects/Welcome", "/elsewhere"], "Paths into the old folder should be rewritten")
    try fm.createDirectory(at: oldSupport, withIntermediateDirectories: true)
    migrateRenamedApp(oldSupport: oldSupport, newSupport: newSupport, oldSettings: ["fontName": "Courier"], prefs: prefs)
    try require(fm.fileExists(atPath: oldSupport.path) && prefs.string(forKey: "fontName") == "Menlo", "The migration should run only once")
    t.pass("LaTeX Workbench's support folder and settings move to Bivio once, keeping Bivio's own settings")
}

/// Settings saved under the earlier app ID (io.github.<account>.bivio) are found by file name and
/// copied to the current ID once, without overwriting what the current ID already has.
private func checkEarlierAppIDMigration(_ t: TestReport) throws {
    let fm = FileManager.default
    let preferences = t.folder.appendingPathComponent("Preferences")
    try? fm.removeItem(at: preferences)
    try fm.createDirectory(at: preferences, withIntermediateDirectories: true)
    for name in ["io.github.someone.bivio.plist", "io.github.someone.other.plist", "local.bivio.editor.plist", "com.example.bivio.plist"] {
        try Data().write(to: preferences.appendingPathComponent(name))
    }
    try require(earlierAppIDSettingsDomains(in: preferences) == ["io.github.someone.bivio"], "Only io.github.<account>.bivio settings count as Bivio's earlier ID: \(earlierAppIDSettingsDomains(in: preferences))")
    let suite = "local.bivio.editor.tests.migration"
    UserDefaults().removePersistentDomain(forName: suite)
    guard let prefs = UserDefaults(suiteName: suite) else { try require(false, "Test settings store"); return }
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    prefs.set("kept", forKey: "fontName")
    migrateEarlierAppIDSettings([["fontName": "old", "lastProject": "/p", "migratedFromLaTeXWorkbench": true]], prefs: prefs)
    try require(prefs.string(forKey: "fontName") == "kept" && prefs.string(forKey: "lastProject") == "/p" && prefs.bool(forKey: "migratedFromLaTeXWorkbench"),
                "Earlier settings fill in what's missing without overwriting current ones, including the Workbench flag")
    migrateEarlierAppIDSettings([["lastProject": "/other"]], prefs: prefs)
    try require(prefs.string(forKey: "lastProject") == "/p", "The earlier-ID migration runs only once")
    t.pass("settings from the earlier app ID are found by name and copied once, without overwriting current ones")
}
