import Foundation

/// Rules of TeX's line and page layout that the importer reads back from a PDF. Each case is a
/// small document written for the rule, or a generated one where the case depends on where a page
/// happens to break, and each failed before the importer knew the rule. The rebuilt document must
/// keep the structure the rule implies and compile to the same pages.
func runPDFImportLayoutTests(_ t: TestReport) throws {
    let fm = FileManager.default
    // The generated documents load mathptmx and TikZ, which the bundled cache doesn't ship.
    let compiler = try pdfImportCompiler(t, extra: ["mathptmx.sty"])

    /// Compiles source, imports the PDF, compiles the result, compares: the rebuilt source, the ink F1
    /// of each page, and the page breaks the page-break model was sure of and reproduced; or nil after
    /// recording why.
    func rebuild(_ name: String, _ source: String, generated: Bool = false, compare: Bool = true) throws -> (tex: String, pages: [Double], sure: Int, reproduced: Int)? {
        let dir = t.folder.appendingPathComponent(name)
        let original = dir.appendingPathComponent("original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try source.write(to: original.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        if generated {
            try DocumentGenerator.corpusMetaStyle.write(to: original.appendingPathComponent("corpusmeta.sty"), atomically: true, encoding: .utf8)
            try TestAssets.write(to: original)
        }
        let first = compiler.build(main: original.appendingPathComponent("main.tex"), output: dir.appendingPathComponent("original-build"))
        guard first.success, let a = first.pdf else { t.fail("\(name): the original didn't compile: \(first.log.suffix(800))"); return nil }
        let result: PDFImport.Result
        do { result = try PDFImport.run(input: a, destination: dir.appendingPathComponent("reconstructed")) }
        catch { t.fail("\(name): import failed: \(error)"); return nil }
        let main = result.project.appendingPathComponent("main.tex")
        let stats = result.report["stats"] as? [String: Any] ?? [:]
        let sure = (stats["pageBreaksModelled"] as? Int) ?? 0, reproduced = (stats["pageBreaksReproduced"] as? Int) ?? 0
        guard compare else { return (try String(contentsOf: main, encoding: .utf8), [], sure, reproduced) }
        let second = compiler.build(main: main, output: dir.appendingPathComponent("reconstructed-build"))
        guard second.success, let b = second.pdf else { t.fail("\(name): the rebuilt source didn't compile: \(second.log.suffix(800))"); return nil }
        let comparison = try compareImportedPDFs(a, b, tex: main, folder: dir)
        let pages = (comparison["pages"] as? [[String: Any]] ?? []).compactMap { $0["inkF1"] as? Double }
        t.note("\(name): page ink F1 \(pages.map { String(format: "%.3f", $0) }.joined(separator: " "))")
        return (try String(contentsOf: main, encoding: .utf8), pages, sure, reproduced)
    }
    func samePages(_ name: String, _ pages: [Double], _ minimum: Double) {
        t.check(!pages.isEmpty && pages.allSatisfy { $0 >= minimum }, "\(name): every rebuilt page matches its original (ink F1 >= \(minimum))")
    }

    // A fraction bar is as wide as its numerator's or denominator's box, past their ink: a radical's
    // bar, a nested fraction's null delimiter space. Both formulas must come back whole.
    if let r = try rebuild("nested-fractions", #"""
        \documentclass{article}
        \usepackage{amsmath}
        \begin{document}
        Prose before the formulas runs long enough to fill a line of a paragraph and wrap onto the next one.
        The first formula $\frac{\sqrt{\frac{\beta}{\alpha}}}{\lambda_{ij}}$ sits inside a sentence, and the
        second one, $\frac{\frac{k}{b}=1+y}{\lambda+10}$, does too, followed by more words that finish the
        paragraph.
        \end{document}
        """#) {
        let compact = r.tex.filter { !$0.isWhitespace }
        t.check(compact.contains(#"\frac{\sqrt{\frac{\beta}{\alpha}}}{\lambda_{ij}}"#), "nested-fractions: a fraction over a radical comes back as written")
        t.check(compact.contains(#"\frac{\frac{k}{b}=1+y}{\lambda+10}"#), "nested-fractions: a fraction in a numerator comes back as written")
        samePages("nested-fractions", r.pages, 0.99)
    }

    // Tall inline math pushes its line down by \lineskip rules: the wider gap is not a paragraph break.
    if let r = try rebuild("tall-inline-math", #"""
        \documentclass{article}
        \usepackage{amsmath}
        \begin{document}
        A paragraph of ordinary prose comes first and runs on for several lines, so that the formula
        below lands on a line in the middle of it rather than on the first one. More words follow here
        to make the paragraph long enough for that, with nothing unusual about them at all, just text
        that wraps from one line to the next one in the usual way of a paragraph in an article. Then the
        tall formula $\sqrt{\frac{\sqrt{\frac{\alpha}{\beta}}}{\pi+\beta}}$ appears, and TeX has to set its
        line lower than the others to keep the lines apart. The paragraph then goes on for a few more lines
        of words, again nothing special, so that the line after the formula is part of the same paragraph.

        A second paragraph starts with an indent, as paragraphs do in an article.
        \end{document}
        """#) {
        t.check(!r.tex.contains("\\noindent"), "tall-inline-math: the line under a tall formula stays in its paragraph")
        samePages("tall-inline-math", r.pages, 0.99)
    }

    // A nested list that runs over page breaks: the next page opens with second-level items.
    let items = (1...70).map { "  \\item Nested item \($0) carries enough words to fill most of a line of the list, and then some more." }
    if let r = try rebuild("list-across-pages", """
        \\documentclass{article}
        \\begin{document}
        A list that runs over a page break, nested:
        \\begin{itemize}
        \\item First item.
        \\item Second item, with a nested list:
          \\begin{itemize}
        \(items.joined(separator: "\n"))
          \\end{itemize}
        \\item Last item.
        \\end{itemize}
        Text after the list.
        \\end{document}
        """) {
        t.check(r.pages.count > 1, "list-across-pages: the list runs over at least one page break")
        t.check(r.tex.components(separatedBy: "\\begin{itemize}").count - 1 == 2, "list-across-pages: the second-level items stay one nested list across pages")
        samePages("list-across-pages", r.pages, 0.99)
    }

    // Generated seed 133: its only equation opens page 2, which TeX allows only after a blank line
    // (\predisplaypenalty is 10000), so the rebuilt source has one there.
    if let r = try rebuild("display-opens-page", DocumentGenerator.document(seed: 133).1, generated: true) {
        t.check(r.tex.range(of: #"\n[ \t]*\n\\begin\{equation\}"#, options: .regularExpression) != nil, "display-opens-page: a blank line before the equation that opens a page")
        samePages("display-opens-page", r.pages, 0.98)
    }

    // A tall equation after a long line, with a heading below it, sits the same with or without a
    // blank line before it. Here the page breaks tell: with one, TeX can't shrink the space above the
    // equation and the last section moves to a second page; without one, everything fits on the
    // first. The page-break model must find the blank line where there is one, and only there.
    for blank in [true, false] {
        let name = blank ? "display-settled-by-page-breaks" : "display-left-without-blank-line"
        if let r = try rebuild(name, pageBreakDocument(blank: blank)) {
            t.check(r.pages.count == (blank ? 2 : 1), "\(name): the original has \(blank ? 2 : 1) page\(blank ? "s" : "")")
            let found = r.tex.range(of: #"\n[ \t]*\n\\begin\{equation\}"#, options: .regularExpression) != nil
            t.check(found == blank, "\(name): \(blank ? "a" : "no") blank line before the equation")
            samePages(name, r.pages, 0.99)
        }
    }

    // A long document (182 pages) whose 300 equations all follow their text directly, each a tall one
    // after a long line, so the page-break model weighs every one. It must add no blank line, and every
    // page break it is sure of must be right: without the 1.5 bp margin it gets one wrong here, without
    // \maxdepth or without leaving footnote lines from the next page unjudged, others. (Not compared
    // page by page: too long for this suite.)
    if let r = try rebuild("long-document", longDocument(sections: 300), compare: false) {
        let blanks = (try? NSRegularExpression(pattern: #"\n[ \t]*\n\\begin\{equation\}"#))?.numberOfMatches(in: r.tex, range: NSRange(r.tex.startIndex..., in: r.tex)) ?? -1
        t.check(blanks == 0, "long-document: no blank line added before any of the 300 equations (\(blanks) added)")
        t.check(r.reproduced == r.sure && r.sure >= 120, "long-document: the page-break model is right about every page break it is sure of (\(r.reproduced) of \(r.sure); at least 120)")
    }

    // Generated seed 107: a table typed between paragraphs, then a heading, at the foot of a page.
    // After the float LaTeX adds \vskip -\parskip, so the heading's space adds to the \intextsep and
    // its penalty comes after both: the page-break model must be sure of both breaks and get them right.
    if let r = try rebuild("float-then-heading", DocumentGenerator.document(seed: 107).1, generated: true) {
        t.check(r.sure == r.pages.count && r.reproduced == r.sure,
                "float-then-heading: the page-break model is sure of every page break and reproduces each (\(r.reproduced) of \(r.sure), \(r.pages.count) pages)")
        samePages("float-then-heading", r.pages, 0.98)
    }

    // TeX's \clubpenalty also applies to the first line after a display. On the first page here the
    // lists' stretch makes a break right after an equation cheap, and keeping the next line costs the
    // club penalty, so TeX breaks after the equation; without that penalty the model keeps the line.
    if let r = try rebuild("club-after-display", clubAfterDisplayDocument()) {
        t.check(r.reproduced == r.sure && r.sure >= 3, "club-after-display: the page-break model is right about every page break it is sure of (\(r.reproduced) of \(r.sure); at least 3)")
        samePages("club-after-display", r.pages, 0.99)
    }

    // Generated seed 105: a captioned figure ends a paragraph on a full page. Typed after a blank line
    // it stays under the text; typed inside the paragraph TeX would set it lower.
    if let r = try rebuild("float-after-paragraph", DocumentGenerator.document(seed: 105).1, generated: true) {
        t.check(r.tex.range(of: #"\n[ \t]*\n\\begin\{figure\}"#, options: .regularExpression) != nil, "float-after-paragraph: a blank line before the figure that ends a paragraph")
        samePages("float-after-paragraph", r.pages, 0.98)
    }
}

/// The page-break case: a section of prose, a tall equation after a long line, then a short last
/// section. The length of the prose puts the equation where the blank line decides the page break.
private func pageBreakDocument(blank: Bool) -> String {
    let words = "the model reads each page as TeX set it and works out where the lines and spaces would go".split(separator: " ").map(String.init)
    func para(_ k: Int, _ seed: Int) -> String {
        let s = (0..<k).map { words[($0 * 7 + seed) % words.count] }.joined(separator: " ").lowercased()
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }
    let n = 482
    var body = [#"\documentclass{article}"#, #"\usepackage{amsmath}"#, #"\begin{document}"#, #"\section{Opening}"#]
    for p in 0..<(n / 60) { body += [para(60, p), ""] }
    body.append(para(n % 60 + 1, 99) + " " + para(40, 7) + " and then a long last line of prose that runs right across the measure")
    if blank { body.append("") }
    body += [#"\begin{equation}"#, #"  \int_0^1 \frac{\frac{a}{b}}{c + 1}\,dx = \sum_{k=1}^{n} k"#, #"\end{equation}"#,
             #"\section{Closing}"#, para(30, 3), "", #"\end{document}"#]
    return body.joined(separator: "\n")
}

/// The club-after-display case: a paragraph whose length sets where the pages break, then six times a
/// list of eight items (8 pt of stretch between items), a short paragraph, an equation and a paragraph.
private func clubAfterDisplayDocument() -> String {
    let words = ("the model reads each page as TeX set it and works out where the lines and spaces would go "
        + "while every list item adds a little stretch between its neighbours").split(separator: " ").map(String.init)
    func para(_ k: Int, _ seed: Int) -> String {
        let s = (0..<k).map { words[($0 * 7 + seed) % words.count] }.joined(separator: " ").lowercased()
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }
    let names = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma".split(separator: " ").map(String.init)
    var body = [#"\documentclass{article}"#, #"\usepackage{amsmath}"#, #"\begin{document}"#, #"\section{Opening}"#, para(20 + 25 * 13, 1), ""]
    for b in 0..<6 {
        body.append(#"\begin{enumerate}"#)
        body += (0..<8).map { k in "  \\item The \(names[(b * 8 + k) % names.count]) case holds for \(k + 2 * b + 3) terms." }
        body += [#"\end{enumerate}"#, ""]
        body += [para(24, b + 20), #"\begin{equation}"#, "  \\int_0^{\(b + 1)} f(x)\\,dx = \\frac{a}{b}", #"\end{equation}"#, para(60, b + 3), ""]
    }
    body.append(#"\end{document}"#)
    return body.joined(separator: "\n")
}

/// A long document of sections of prose, each ending with a tall equation right after a long line
/// (no blank line), and a footnote now and then; from a fixed pseudo-random sequence.
private func longDocument(sections: Int) -> String {
    var state: UInt64 = 7
    func next(_ m: Int) -> Int { state = (state * 1103515245 + 12345) % 2147483648; return Int(state >> 16) % m }
    let words = "model data value theory energy system signal local global method result linear random sample process structure surface layer".split(separator: " ").map(String.init)
    func sentence(_ n: Int) -> String {
        let s = (0..<n).map { _ in words[next(words.count)] }.joined(separator: " ")
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }
    var out = [#"\documentclass{article}"#, #"\usepackage{amsmath}"#, #"\begin{document}"#]
    for s in 1...sections {
        let w = words[next(words.count)]; let first = w.prefix(1).uppercased() + w.dropFirst()
        out.append(#"\section{"# + first + " " + words[next(words.count)] + "}")
        for _ in 0..<3 {
            let count = 3 + next(4)
            var text = (0..<count).map { _ in sentence(8 + next(9)) }.joined(separator: " ")
            if next(100) < 15 { text += #"\footnote{"# + sentence(10) + "}" }
            out += [text, ""]
        }
        out.append((0..<3).map { _ in sentence(12) }.joined(separator: " ") + " and a long final line of prose that runs across the measure")
        out.append(#"\begin{equation} \int_0^1 \frac{\frac{a}{b}}{c + "# + String(s) + #"}\,dx = \sum_{k=1}^{n} k \end{equation}"#)
    }
    out.append(#"\end{document}"#)
    return out.joined(separator: "\n")
}
