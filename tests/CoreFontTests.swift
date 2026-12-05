import AppKit
import PDFKit

/// Covers the seed cache the app ships (scripts/build.sh's warm-up, tests/cache-warmup/,
/// scripts/texcache_audit.py) and Sources/TeXCacheSeed.swift: every warm-up probe (each text size
/// and shape in TU, T1 and OT1, Computer Modern and Latin Modern, fontspec, math) builds offline
/// from the bundled cache with the fonts it asks for; the files from reported failures are there;
/// every core file is there and every font has its glyphs; a newer seed fills in an older cache.
/// No network.
func runCoreFontTests(_ t: TestReport) throws {
    let fm = FileManager.default
    let warmup = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("cache-warmup")
    let seed = Bundle.main.resourceURL!.appendingPathComponent("TeXCache")
    let engine = bundledCompiler()

    // Fonts each probe must embed: the smallest and largest size of each shape it asks for.
    let expected: [String: [String]] = [
        "probe-tu": ["LMRoman5-Regular", "LMRoman9-Italic", "LMRoman17-Regular", "LMRomanSlant8-Regular", "LMRomanCaps10-Regular",
                     "LMRoman5-Bold", "LMRoman10-BoldItalic", "LMMono8-Regular", "LMMono12-Regular", "LMSans8-Regular", "LMSans17-Regular"],
        "probe-t1": ["LMRoman5-Regular", "LMRoman17-Regular", "LMRoman7-Italic", "LMRomanSlant17-Regular", "LMRomanCaps10-Regular",
                     "LMRoman5-Bold", "LMRoman10-BoldItalic", "LMMono8-Regular", "LMSans17-Regular"],
        "probe-cm": ["SFRM0500", "SFRM2488", "SFTI0500", "SFTI2488", "SFSL0500", "SFCC2488", "SFBX0500", "SFBI2488", "SFTT0800", "SFTT2488",
                     "SFSS0500", "SFSS2488", "CMR5", "CMR17", "CMTI7", "CMTI12", "CMSL8", "CMCSC10", "CMBX5", "CMBX12", "CMBXTI10", "CMTT8", "CMSS17"],
        "probe-lmodern": ["LMRoman5-Regular", "LMRoman9-Italic", "LMMathItalic5-Regular", "LMMathItalic12-Regular", "LMMathSymbols5-Regular",
                          "LMMathExtension10-Regular", "LMMathItalic5-Bold", "LMMathSymbols10-Bold", "MSBM5", "EUFM5", "EUFB10"],
        "probe-fontspec": ["LMRoman10-Regular", "LMRomanCaps10-Regular", "LMRomanSlant10-Regular", "rsfs5", "rsfs7", "rsfs10", "CMMI5", "MSBM7"],
        "probe-math": ["CMMI5", "CMMI12", "CMSY5", "CMSY10", "CMEX7", "CMEX10", "CMR5", "CMMIB5", "CMBSY5", "CMBX5", "MSAM5", "MSAM10",
                       "MSBM5", "MSBM7", "MSBM10", "EUFM5", "EUFB10", "EUSM5", "EUSB10", "LASY5", "LASY10", "LINE10", "LCIRCLE10"],
    ]
    let probes = try fm.contentsOfDirectory(at: warmup, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "tex" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    try require(Set(expected.keys).isSubset(of: Set(probes.map { $0.deletingPathExtension().lastPathComponent })), "Warm-up probes missing from \(warmup.path)")
    for probe in probes {
        let name = probe.deletingPathExtension().lastPathComponent
        let result = engine.build(main: probe, output: t.folder.appendingPathComponent(name))
        guard result.success, let pdf = result.pdf else {
            t.fail("\(name) didn't build offline from the bundled cache: \(String(result.log.suffix(1200)))"); continue
        }
        let fonts = embeddedFonts(pdf)
        let absent = (expected[name] ?? []).filter { want in !fonts.contains { $0 == want || $0.hasPrefix(want + "-") } }
        t.check(absent.isEmpty, "\(name) builds offline and embeds the fonts it asks for\(absent.isEmpty ? "" : "; missing \(absent) from \(fonts.sorted())")")
    }

    // The failures this cache was made complete for: XeTeX's default italic at 9pt, blackboard
    // bold at 7pt, a 5pt second-level script, T1 through fontenc, Computer Modern at 9pt.
    let held = PackageInventory(cache: seed).installedFiles()
    let reported = ["lmroman9-italic.otf", "msbm7.pfb", "cmr5.pfb", "fontenc.sty", "cmr9.tfm", "cmr9.pfb"]
    t.check(reported.allSatisfy(held.contains), "The bundled cache holds \(reported.filter { !held.contains($0) }.isEmpty ? "every file reported missing" : "too little: \(reported.filter { !held.contains($0) })")")
    let project = t.folder.appendingPathComponent("Reported")
    try fm.createDirectory(at: project, withIntermediateDirectories: true)
    let reportedDocument = project.appendingPathComponent("main.tex")
    try #"""
    \documentclass{article}
    \usepackage[T1]{fontenc}
    \usepackage{amssymb}
    \begin{document}
    {\small\itshape Small italic.} $x_{\mathbb{R}} + 2^{2^{2}}$ {\fontencoding{OT1}\fontfamily{cmr}\small\selectfont Computer Modern at 9pt.}
    \end{document}
    """#.write(to: reportedDocument, atomically: true, encoding: .utf8)
    let built = engine.build(main: reportedDocument, output: project.appendingPathComponent("build"))
    t.check(built.success, "A document using each reported font builds offline\(built.success ? "" : ": \(String(built.log.suffix(1200)))")")

    // Every core file, and the glyph and encoding files of every font in the cache (pdftex.map
    // names them): a metric without its glyphs stops xdvipdfmx.
    let list = try String(contentsOf: warmup.appendingPathComponent("core-files.txt"), encoding: .utf8)
        .components(separatedBy: "\n").map { $0.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let unlisted = list.filter { !held.contains($0) }
    t.check(list.count > 1000 && unlisted.isEmpty, "The bundled cache holds all \(list.count) core files\(unlisted.isEmpty ? "" : "; missing \(unlisted.prefix(20))")")
    let glyphless = glyphlessFonts(cache: seed, held: held)
    let tfms = held.filter { $0.hasSuffix(".tfm") }.count
    t.check(tfms > 400 && glyphless.isEmpty, "Each of the \(tfms) fonts in the bundled cache has its glyph and encoding files\(glyphless.isEmpty ? "" : "; missing \(glyphless.prefix(20))")")

    // A newer seed fills in an older cache, keeping what is there and leaving other bundles alone.
    let scratch = t.folder.appendingPathComponent("Seed merge")
    let newSeed = scratch.appendingPathComponent("seed"), cache = scratch.appendingPathComponent("Application Support/TeXCache")
    func write(_ text: String, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    for (path, text) in [("bundles/data/D/a.sty", "new a"), ("bundles/data/D/msbm7.pfb", "glyphs"), ("bundles/data/D.index", "index"),
                         ("bundles/data/F/other.sty", "other bundle"), ("formats/D-latex.fmt", "format")] { try write(text, path, in: newSeed) }
    try fm.createSymbolicLink(at: newSeed.appendingPathComponent("bundles/data/D/link.sty"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    try require(try TeXCacheSeed.apply(seed: newSeed, to: cache) == 1 && fm.fileExists(atPath: cache.appendingPathComponent("formats/D-latex.fmt").path),
                "A first launch should copy the whole seed")
    try fm.removeItem(at: cache)
    try write("installed a", "bundles/data/D/a.sty", in: cache)
    try write("installed b", "bundles/data/D/b.sty", in: cache)
    try write("kept", "bundles/data/E/e.sty", in: cache)
    let copied = try TeXCacheSeed.apply(seed: newSeed, to: cache)
    let data = cache.appendingPathComponent("bundles/data")
    try require(copied == 1 && (try? String(contentsOf: data.appendingPathComponent("D/msbm7.pfb"), encoding: .utf8)) == "glyphs", "A later launch should add the file the seed gained (copied \(copied))")
    try require((try String(contentsOf: data.appendingPathComponent("D/a.sty"), encoding: .utf8)) == "installed a" && fm.fileExists(atPath: data.appendingPathComponent("D/b.sty").path)
                && fm.fileExists(atPath: data.appendingPathComponent("E/e.sty").path), "Files already in the cache should stay as they are")
    try require(!fm.fileExists(atPath: data.appendingPathComponent("F").path) && (try? fm.destinationOfSymbolicLink(atPath: data.appendingPathComponent("D/link.sty").path)) == nil,
                "A bundle the cache doesn't use, and links, should not be copied")
    try require(try TeXCacheSeed.apply(seed: newSeed, to: cache) == 0, "Nothing should be copied twice")
    t.pass("a newer seed adds its new files to an existing cache, keeping installed files and other bundles")
}

/// The fonts a PDF embeds or names (BaseFont), without subset prefixes ("ABCDEF+CMR10" is CMR10).
func embeddedFonts(_ url: URL) -> Set<String> {
    guard let document = CGPDFDocument(url as CFURL) else { return [] }
    var names = Set<String>()
    for index in stride(from: 1, through: document.numberOfPages, by: 1) {
        guard let page = document.page(at: index)?.dictionary else { continue }
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { continue }
        CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
            var font: CGPDFDictionaryRef?, base: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &base), let base {
                let name = String(cString: base)
                names.insert(name.split(separator: "+", maxSplits: 1).last.map(String.init) ?? name)
            }
            return true
        }, nil)
    }
    return names
}

/// Glyph and encoding files that pdftex.map names for a cached font metric and the cache lacks.
func glyphlessFonts(cache: URL, held: Set<String>) -> [String] {
    let data = cache.appendingPathComponent("bundles/data")
    let folders = (try? FileManager.default.contentsOfDirectory(at: data, includingPropertiesForKeys: nil)) ?? []
    guard let map = folders.lazy.map({ $0.appendingPathComponent("pdftex.map") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
          let text = try? String(contentsOf: map, encoding: .isoLatin1) else { return ["pdftex.map"] }
    var missing: [String] = []
    for line in text.split(separator: "\n") {
        let words = line.split(separator: " ")
        guard let first = words.first, !"%#*;".contains(first.first!), held.contains(first + ".tfm") else { continue }
        for word in words.dropFirst() where word.hasPrefix("<") {
            let file = String(word.drop { $0 == "<" || $0 == "[" })
            if !file.isEmpty && !held.contains(file) { missing.append("\(first): \(file)") }
        }
    }
    return missing
}
