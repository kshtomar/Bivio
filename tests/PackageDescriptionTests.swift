import AppKit
import PDFKit

/// Covers Sources/PackageDescription.swift: splitting descriptions into text, code and maths,
/// which pieces have something to show, compiled previews (installed packages only), and the
/// laid-out text.
func runPackageDescriptionTests(_ t: TestReport) throws {
    let pieces=describePieces("Use \\usepackage[opt]{foo} with \\LaTeX{}. Some write $1\\ldotp\\ldotp m$, others $\\{j:1\\leq j\\leq m\\}$; costs \\$5; keyword $Id$.")
    try require(pieces == [.text("Use "),.code("\\usepackage[opt]{foo}"),.text(" with LaTeX. Some write "),.math("1\\ldotp\\ldotp m"),.text(", others "),.math("\\{j:1\\leq j\\leq m\\}"),.text("; costs $5; keyword "),.code("$Id$"),.text(".")],"Description pieces: \(pieces)")
    let inventory=PackageInventory(cache:Bundle.main.resourceURL!.appendingPathComponent("TeXCache"))
    let installedBefore=inventory.installedFiles()
    let renderer=SnippetRenderer(compiler:bundledCompiler(),scratch:t.folder.appendingPathComponent("previews"))
    let fragments=pieces.compactMap(renderableSource)
    try require(fragments == ["$1\\ldotp\\ldotp m$","$\\{j:1\\leq j\\leq m\\}$"],"Renderable fragments: \(fragments)")
    try require(renderableSource(.code("\\fbox{boxed}")) == "\\fbox{boxed}" && renderableSource(.code("\\label{x}")) == nil && renderableSource(.code("\\foo")) == nil,"Command rendering rules")
    let previews=renderer.renderNow(fragments+["\\fbox{boxed}","$\\undefinedmacro$"])
    try require(previews.count == 3 && previews.values.allSatisfy{$0.size.width>$0.size.height && $0.size.height>8 && $0.size.height<40},"Previews: \(previews.mapValues{$0.size})")
    let laidOut=describeAttributed(describePieces("Some write $1\\ldotp\\ldotp m$, others \\fbox{boxed}. Then \\usepackage{x} ends."),images:previews).string
    try require(laidOut == "Some write\n\u{202F}$1\\ldotp\\ldotp\u{00A0}m$\u{202F}\n\u{FFFC}\nothers\n\u{202F}\\fbox{boxed}\u{202F}\n\u{FFFC}\nThen \u{202F}\\usepackage{x}\u{202F} ends." && !laidOut.contains("→"),"Layout: \(laidOut.debugDescription)")
    try require(inventory.installedFiles() == installedBefore,"Rendering previews changed the package cache")
    t.pass("descriptions show commands as code and maths as code plus a compiled preview; bad maths shows code only; nothing downloads")
}
