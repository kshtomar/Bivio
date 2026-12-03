import Foundation

func runProjectStorageTests(_ t: TestReport) throws {
    let fm = FileManager.default
    let root = t.folder.appendingPathComponent("legacy-project")
    let old = root.appendingPathComponent(".folio")
    let new = root.appendingPathComponent(".workbench")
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
}
