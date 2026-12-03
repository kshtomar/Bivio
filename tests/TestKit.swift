import AppKit
import PDFKit

// Shared helpers for every test suite. Each suite lives in its own file in tests/ and is listed,
// with the source files it covers, in TestRegistry.swift.

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "BivioTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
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

/// The text of every visible label and text field under a view, for checking what a pane says.
func allText(in view: NSView) -> String {
    guard !view.isHidden else { return "" }
    var parts: [String] = []
    if let field = view as? NSTextField { parts.append(field.stringValue) }
    for child in view.subviews { parts.append(allText(in: child)) }
    return parts.filter { !$0.isEmpty }.joined(separator: "\n")
}

/// A stand-in TeX Live bin folder, so the TeX Live engines can be tested on a Mac without one.
/// Its latexmk (and, when withLatexmk is false, pdflatex/lualatex/xelatex) writes the arguments
/// and TEXINPUTS it got to <outdir>/call.txt, appends a line per run to <outdir>/calls.txt (the
/// sandbox lets a build write only its output folder), and copies `pdf` in
/// as the output. A source containing "FAIL" makes it fail with a file:line: error.
func makeFakeTeXLive(in folder: URL, pdf: URL, withLatexmk: Bool = true) throws -> TeXLive {
    let fm = FileManager.default
    let bin = folder.appendingPathComponent("texlive-bin")
    try? fm.removeItem(at: bin)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    // Inside the stand-in's own folder: a sandboxed build reads only its TeX installation and project.
    let sample = bin.appendingPathComponent("sample.pdf")
    try fm.copyItem(at: pdf, to: sample)
    let script = """
    #!/bin/sh
    out="."; src=""
    for a in "$@"; do case "$a" in -outdir=*) out="${a#-outdir=}";; -output-directory=*) out="${a#-output-directory=}";; *.tex) src="$a";; esac; done
    { echo "$(basename "$0")"; for a in "$@"; do echo "$a"; done; echo "TEXINPUTS=$TEXINPUTS"; echo "TEXMFVAR=${TEXMFVAR:-}"; echo "TEXMFCACHE=${TEXMFCACHE:-}"; echo "TMPDIR=${TMPDIR:-}"; } > "$out/call.txt"
    echo "$(basename "$0") $src" >> "$out/calls.txt"
    if grep -q FAIL "$src"; then echo "./$src:3: Undefined control sequence."; exit 12; fi
    cp '\(sample.path)' "$out/${src%.tex}.pdf"
    echo "Output written on ${src%.tex}.pdf"
    """
    for name in (withLatexmk ? ["latexmk"] : []) + ["pdflatex", "lualatex", "xelatex"] {
        let url = bin.appendingPathComponent(name)
        try script.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    return TeXLive(bin: bin)
}
