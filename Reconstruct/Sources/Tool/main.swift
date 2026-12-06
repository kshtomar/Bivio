import Foundation

// pdf2tex: rebuilds editable LaTeX from a PDF, and compares two PDFs.
//
//   pdf2tex reconstruct in.pdf -o folder [--engine pdflatex|xelatex|lualatex]
//                                       [--compile pdflatex|xelatex|lualatex|auto|tectonic:/path] [--json]
//   pdf2tex compare original.pdf rebuilt.pdf [--tex main.tex] [--json] [--png folder]
//   pdf2tex inspect in.pdf
//   pdf2tex metadata in.pdf

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func fail(_ msg: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func flag(_ name: String) -> Bool { args.contains(name) }
func json(_ obj: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
    return String(decoding: d, as: UTF8.self)
}

guard let cmd = args.first else {
    fail("usage: pdf2tex reconstruct in.pdf -o folder [--engine E] [--compile E|auto|tectonic:/path] [--json]\n       pdf2tex compare a.pdf b.pdf [--tex main.tex] [--json] [--png folder]\n       pdf2tex inspect in.pdf | metadata in.pdf | version")
}

switch cmd {
case "version":
    print("pdf2tex 1.0 (PDFium chromium/8193)")

case "reconstruct":
    guard args.count >= 2 else { fail("usage: pdf2tex reconstruct in.pdf -o folder") }
    let input = URL(fileURLWithPath: args[1])
    let outDir = URL(fileURLWithPath: option("-o") ?? input.deletingPathExtension().path + "-latex")
    var opts = ReconstructOptions()
    opts.engine = option("--engine")
    if let n = option("--main") { opts.mainName = n }
    let rec: Reconstructor
    do { rec = try Reconstructor(url: input, options: opts) } catch { fail("\(error)", code: 3) }
    var out = rec.run()
    let fm = FileManager.default
    do {
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        for f in out.files {
            let u = outDir.appendingPathComponent(f.path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try f.data.write(to: u)
        }
        try out.tex.write(to: outDir.appendingPathComponent(opts.mainName), atomically: true, encoding: .utf8)
    } catch { fail("Can't write to \(outDir.path): \(error)", code: 4) }
    var report = out.report
    report["main"] = outDir.appendingPathComponent(opts.mainName).path
    report["files"] = out.files.map { $0.path }
    if let c = option("--compile") {
        let kind = c == "auto" ? out.engine : c
        guard var engine = CompileEngine.find(kind) else { fail("No \(kind) on this Mac.", code: 5) }
        if let cache = ProcessInfo.processInfo.environment["TECTONIC_CACHE_DIR"] { engine.environment["TECTONIC_CACHE_DIR"] = cache }
        if engine.kind == "tectonic" { engine.extraArguments = (option("--tectonic-args") ?? "").split(separator: " ").map(String.init) }
        let outcome = Repair.compileAndRepair(tex: out.tex, in: outDir, mainName: opts.mainName, engine: engine)
        out.tex = outcome.tex
        report["compiled"] = outcome.compiled
        report["repairs"] = outcome.repairs
        report["pdf"] = outcome.pdf?.path ?? NSNull()
        if !outcome.compiled {
            report["compileLogTail"] = outcome.log.components(separatedBy: "\n").suffix(40).joined(separator: "\n")
        }
    }
    if flag("--json") { print(json(report)) } else {
        print("Wrote \(report["main"]!) (\(out.files.count) image file\(out.files.count == 1 ? "" : "s"))")
        if let c = report["compiled"] as? Bool { print(c ? "Compiled." : "Did not compile.") }
        for w in out.report["warnings"] as? [String] ?? [] { print("warning: \(w)") }
        for r in report["repairs"] as? [String] ?? [] { print("repair: \(r)") }
    }
    if let c = report["compiled"] as? Bool, !c { exit(1) }

case "compare":
    guard args.count >= 3 else { fail("usage: pdf2tex compare a.pdf b.pdf") }
    let a = URL(fileURLWithPath: args[1]), b = URL(fileURLWithPath: args[2])
    do {
        let r = try PDFComparison.compare(original: a, rebuilt: b, tex: option("--tex").map { URL(fileURLWithPath: $0) },
                                          pngFolder: option("--png").map { URL(fileURLWithPath: $0) })
        if flag("--json") { print(json(r.dictionary)) } else { print(r.summary) }
    } catch { fail("\(error)", code: 3) }

case "images":
    guard args.count >= 2 else { fail("usage: pdf2tex images file.pdf") }
    do {
        let src = try PDFSource(url: URL(fileURLWithPath: args[1]))
        for i in 0..<src.pageCount {
            for img in src.page(i).images {
                print("page \(i + 1) \(img.pixelWidth)x\(img.pixelHeight) \(img.fileExtension) at \(img.rect.minX.fmt()),\(img.rect.minY.fmt()) \(img.rect.width.fmt())x\(img.rect.height.fmt()) hash \(img.hash.prefix(24))…")
            }
        }
    } catch { fail("\(error)", code: 3) }

case "metadata":
    guard args.count >= 2 else { fail("usage: pdf2tex metadata in.pdf") }
    do {
        let src = try PDFSource(url: URL(fileURLWithPath: args[1]))
        let md = SourceMetadata.read(src)
        print(json(["info": src.info, "packages": md.packages.map { ($0.options.map { "[\($0)]" } ?? "") + $0.name },
                    "class": md.documentClass ?? NSNull(), "classOptions": md.classOptions, "engine": md.engine ?? NSNull(),
                    "xmp": src.xmp != nil] as [String: Any]))
    } catch { fail("\(error)", code: 3) }

case "inspect":
    guard args.count >= 2 else { fail("usage: pdf2tex inspect file.pdf") }
    do {
        let src = try PDFSource(url: URL(fileURLWithPath: args[1]))
        let layout = DocumentLayout(source: src, withImages: false)
        let mt = layout.metrics
        print("metrics size=\(mt.size) class=\(mt.classSize) skip=\(mt.baselineSkip.fmt()) indent=\(mt.parIndent.fmt()) left=\(mt.left.fmt()) right=\(mt.right.fmt()) top=\(mt.top.fmt()) bottom=\(mt.bottom.fmt()) twocol=\(mt.twoColumn) ragged=\(mt.raggedRight)")
        for p in layout.pages {
            print("== page \(p.index + 1) lines=\(p.lines.count) regions=\(p.regions.count) rules=\(p.rules.count) header=\(p.header.map { $0.text }) footer=\(p.footer.map { $0.text })")
            for l in p.lines {
                let fonts = Set(l.glyphs.map { layout.styles[$0.font].name }).sorted().joined(separator: ",")
                print(String(format: "  c%d y=%7.2f x=%6.2f-%6.2f s=%5.2f | %@ | %@", l.column, l.baseline, l.left, l.right, l.size, l.text, fonts))
            }
            for r in p.regions { print("  region \(r.box.minX.fmt()),\(r.box.minY.fmt()) \(r.box.width.fmt())x\(r.box.height.fmt()) paths=\(r.paths.count) images=\(r.images.count) labels=\(r.lines.map { $0.text }) rotated=\(r.rotated.count)") }
            for r in p.rules { print("  rule h=\(r.horizontal) t=\(r.thickness.fmt()) \(r.box.minX.fmt())..\(r.box.maxX.fmt()) y=\(r.y.fmt())") }
        }
    } catch { fail("\(error)", code: 3) }

default:
    fail("unknown command \(cmd)")
}
