import AppKit
import PDFKit

// Shared helpers for every test suite. Each suite lives in its own file in tests/ and is listed,
// with the source files it covers, in TestRegistry.swift.

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "LaTeXWorkbenchTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

/// One suite's results: PASS, FAIL and NOTE lines, echoed to stdout and kept in
/// <folder>/results.txt. finish() writes the summary and ends the process (exit 0 if all passed).
final class TestReport {
    let suite: String
    let folder: URL
    private(set) var lines: [String] = []
    private(set) var passes = 0
    private(set) var failures = 0
    init(suite: String, folder: URL) {
        self.suite = suite; self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func pass(_ message: String) { passes += 1; add("PASS \(message)") }
    func fail(_ message: String) { failures += 1; add("FAIL \(message)") }
    func note(_ message: String) { add("NOTE \(message)") }
    func check(_ ok: Bool, _ message: String) { ok ? pass(message) : fail(message) }
    private func add(_ line: String) {
        lines.append(line); print(line); fflush(stdout)
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
    }
    func finish() -> Never {
        add(failures == 0 ? "ALL \(passes) CHECKS PASSED (\(suite))" : "\(failures) OF \(passes + failures) CHECKS FAILED (\(suite))")
        exit(failures == 0 && passes > 0 ? 0 : 1)
    }
}

/// A view's frame in its window's content coordinates.
func windowRect(_ view: NSView) -> NSRect { view.convert(view.bounds, to: view.window?.contentView) }

/// Saves what a window shows to <folder>/screenshots/<name>.png (renders the live views; no
/// screen-recording permission needed).
func capture(_ window: NSWindow, _ name: String, _ t: TestReport) {
    guard let host = window.contentView else { return }
    host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    let folder = t.folder.appendingPathComponent("screenshots")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    t.note("screenshot \(name).png")
}

/// Runs the main run loop until the condition holds or the time runs out; for window tests. Don't
/// call it from inside a DispatchQueue.main block: main-queue work would not run while it waits.
@discardableResult func waitUntil(_ seconds: Double = 30, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    return true
}

/// The compiler bundled in the built app, using the given package cache.
func bundledCompiler(cache: URL? = nil) -> Compiler {
    Compiler(binary: Bundle.main.resourceURL!.appendingPathComponent("tectonic"),
             cache: cache ?? Bundle.main.resourceURL!.appendingPathComponent("TeXCache"))
}

/// A private copy of the bundled package cache, for tests that install or uninstall.
func scratchCache(in folder: URL) throws -> URL {
    let cache = folder.appendingPathComponent("cache")
    try? FileManager.default.removeItem(at: cache)
    try FileManager.default.copyItem(at: Bundle.main.resourceURL!.appendingPathComponent("TeXCache"), to: cache)
    return cache
}
