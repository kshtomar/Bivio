import AppKit
import PDFKit

/// A piece of a package description: plain text, a LaTeX command shown as code, or inline
/// maths shown as code followed by what it compiles to.
enum DescriptionPiece: Equatable {
    case text(String)
    case code(String)
    case math(String)
}

/// TeX logos and a few text commands read better as their plain names.
private let plainCommands: [String: String] = [
    "LaTeX": "LaTeX", "TeX": "TeX", "LaTeXe": "LaTeX2ε", "BibTeX": "BibTeX", "XeTeX": "XeTeX", "XeLaTeX": "XeLaTeX",
    "LuaTeX": "LuaTeX", "LuaLaTeX": "LuaLaTeX", "pdfTeX": "pdfTeX", "pdfLaTeX": "pdfLaTeX", "eTeX": "e-TeX",
    "ConTeXt": "ConTeXt", "AmS": "AMS", "AMS": "AMS", "MF": "Metafont", "MP": "MetaPost", "ldots": "…", "dots": "…",
    "textendash": "–", "textemdash": "—", "ae": "æ", "oe": "œ", "ss": "ß", "o": "ø", "aa": "å",
]

/// Splits a catalog description into text, code and maths.
func describePieces(_ source: String) -> [DescriptionPiece] {
    let chars = Array(source)
    var pieces: [DescriptionPiece] = []
    var text = ""
    func flush() { if !text.isEmpty { pieces.append(.text(text)); text = "" } }
    func isLetter(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c == "@") }
    /// Reads a {...} or [...] group starting at index j; returns its end (exclusive) or nil.
    func group(at j: Int) -> Int? {
        guard j < chars.count, let close: Character = chars[j] == "{" ? "}" : chars[j] == "[" ? "]" : nil else { return nil }
        var depth = 0, k = j
        while k < chars.count && k - j < 200 {
            if chars[k] == chars[j] { depth += 1 } else if chars[k] == close { depth -= 1; if depth == 0 { return k + 1 } }
            k += 1
        }
        return nil
    }
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if c == "\\", i + 1 < chars.count {
            if isLetter(chars[i + 1]) {
                var j = i + 1
                while j < chars.count && isLetter(chars[j]) { j += 1 }
                let name = String(chars[(i + 1)..<j])
                if let plain = plainCommands[name] {
                    text += plain
                    if j + 1 < chars.count && chars[j] == "{" && chars[j + 1] == "}" { j += 2 }   // \LaTeX{}
                    i = j; continue
                }
                while let end = group(at: j) { j = end }
                flush(); pieces.append(.code(String(chars[i..<j]))); i = j; continue
            }
            // \$ \% \{ \& \_ and friends are just the character; \\ is a line break.
            text += chars[i + 1] == "\\" ? " " : String(chars[i + 1]); i += 2; continue
        }
        if c == "$" {
            let display = i + 1 < chars.count && chars[i + 1] == "$"
            let start = i + (display ? 2 : 1)
            var j = start
            while j < chars.count && chars[j] != "$" && j - start < 160 { if chars[j] == "\\" { j += 1 }; j += 1 }
            if j < chars.count && chars[j] == "$" && j > start {
                let body = String(chars[start..<j]).trimmingCharacters(in: .whitespaces)
                flush()
                // $Id$, $Date$: version-control keywords, not maths.
                if body.range(of: "^[A-Za-z]{2,}$", options: .regularExpression) != nil { pieces.append(.code("$" + body + "$")) }
                else { pieces.append(.math(body)) }
                i = j + (display && j + 1 < chars.count && chars[j + 1] == "$" ? 2 : 1); continue
            }
        }
        text.append(c); i += 1
    }
    flush()
    return pieces
}

/// Commands with nothing to show on the page (setup, structure, references); shown as code only.
private let silentCommands: Set<String> = [
    "usepackage", "RequirePackage", "documentclass", "LoadClass", "begin", "end", "newcommand", "renewcommand",
    "providecommand", "def", "edef", "gdef", "xdef", "let", "input", "include", "includeonly", "label", "ref", "pageref",
    "eqref", "cref", "Cref", "autoref", "cite", "nocite", "citep", "citet", "bibliography", "bibliographystyle", "write",
    "special", "setmainfont", "setmonofont", "setsansfont", "newenvironment", "renewenvironment", "DeclareRobustCommand",
    "DeclareOption", "ProcessOptions", "usetikzlibrary", "includegraphics", "verb", "index", "makeindex", "printindex",
    "maketitle", "tableofcontents", "listoffigures", "listoftables", "newpage", "clearpage", "appendix", "item", "hline",
    "caption", "section", "subsection", "chapter", "part", "paragraph", "footnote", "marginpar", "url", "href", "hyperref",
    "listfiles", "twocolumn", "onecolumn", "pagestyle", "thispagestyle", "setlength", "addtolength", "setcounter",
    "newcounter", "pdfinfo", "hypersetup", "geometry", "foreach", "pause", "only", "frame", "fi", "else", "if",
]

/// The LaTeX source to compile for a piece, if it has something to show: maths always,
/// a command only when it takes an argument and draws something.
func renderableSource(_ piece: DescriptionPiece) -> String? {
    switch piece {
    case .math(let body): return "$" + body + "$"
    case .code(let code):
        guard code.hasPrefix("\\"), code.contains("{"), !code.contains("#") else { return nil }
        let name = code.dropFirst().prefix { $0.isLetter || $0 == "@" }
        return silentCommands.contains(String(name)) || name.contains("@") ? nil : code
    case .text: return nil
    }
}

/// Builds the description. LaTeX that compiles to something becomes a small centred pair, like
/// a displayed equation: the code, with its typeset result just beneath; the text then carries
/// on. Code with nothing to show (\\footnote, \\usepackage{…}) stays inline as a small chip.
func describeAttributed(_ pieces: [DescriptionPiece], images: [String: NSImage], size: CGFloat = 13) -> NSAttributedString {
    let font = NSFont.systemFont(ofSize: size)
    let mono = NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
    let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 3
    let codeRow = NSMutableParagraphStyle(); codeRow.alignment = .center; codeRow.paragraphSpacingBefore = 10; codeRow.paragraphSpacing = 3
    let resultRow = NSMutableParagraphStyle(); resultRow.alignment = .center; resultRow.paragraphSpacing = 10
    let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    var display = base; display[.paragraphStyle] = codeRow
    var below = base; below[.paragraphStyle] = resultRow
    let out = NSMutableAttributedString()
    func chip(_ s: String, _ attrs: [NSAttributedString.Key: Any]) {
        var a = attrs; a[.font] = mono; a[.backgroundColor] = NSColor.quaternaryLabelColor
        // Narrow no-break padding and no-break spaces keep a chip in one piece.
        out.append(NSAttributedString(string: "\u{202F}" + s.replacingOccurrences(of: " ", with: "\u{00A0}") + "\u{202F}", attributes: a))
    }
    func trimTrailingSpaces() {
        while let last = out.string.last, last == " " || last == "\t" { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
    }
    func newLine() { if out.length > 0 && !out.string.hasSuffix("\n") { out.append(NSAttributedString(string: "\n", attributes: base)) } }
    var afterDisplay = false
    for piece in pieces {
        let shown: String
        switch piece {
        case .text(var s):
            if afterDisplay {
                // The sentence carries on after the example: drop the space and a lone comma or full stop.
                s = String(s.drop { $0 == " " })
                if let first = s.first, ",;:.".contains(first) { s = String(s.dropFirst().drop { $0 == " " }) }
            }
            guard !s.isEmpty else { continue }
            out.append(NSAttributedString(string: s, attributes: base)); afterDisplay = false
            continue
        case .math(let body): shown = "$" + body + "$"
        case .code(let c): shown = c
        }
        guard let source = renderableSource(piece), let image = images[source] else {
            chip(shown, base); afterDisplay = false   // nothing to show: keep it in the sentence
            continue
        }
        trimTrailingSpaces(); newLine()
        chip(shown, display)
        out.append(NSAttributedString(string: "\n", attributes: display))
        let attachment = NSTextAttachment(); attachment.image = image
        attachment.bounds = NSRect(x: 0, y: font.descender, width: image.size.width * size / 13, height: image.size.height * size / 13)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttributes(below, range: NSRange(location: 0, length: result.length))
        out.append(result)
        out.append(NSAttributedString(string: "\n", attributes: below))
        afterDisplay = true
    }
    while let last = out.string.last, last.isWhitespace { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
    return out
}

/// Compiles LaTeX fragments ($maths$ or a command) with installed packages only (it never
/// downloads) and returns each as a small image of the typeset result on a white chip.
final class SnippetRenderer {
    private let compiler: Compiler
    private let scratch: URL
    private let queue = DispatchQueue(label: "local.bivio.snippets")
    private var cache: [String: NSImage] = [:]
    private var failed = Set<String>()
    private let lock = NSLock()
    init(compiler: Compiler, scratch: URL) { self.compiler = compiler; self.scratch = scratch }

    func cached(_ snippets: [String]) -> [String: NSImage] {
        lock.lock(); defer { lock.unlock() }
        return cache.filter { snippets.contains($0.key) }
    }
    func needsWork(_ snippets: [String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return snippets.contains { cache[$0] == nil && !failed.contains($0) }
    }

    /// Renders in the background and calls back on the main thread.
    func render(_ snippets: [String], done: @escaping ([String: NSImage]) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.renderNow(snippets)
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Synchronous form, for tests and the background queue.
    func renderNow(_ snippets: [String]) -> [String: NSImage] {
        let todo = snippets.filter { s in lock.lock(); defer { lock.unlock() }; return cache[s] == nil && !failed.contains(s) }
        if !todo.isEmpty {
            // One document for all; if one snippet breaks it, try each on its own.
            var images = compile(todo)
            if images == nil { images = [:]; for s in todo { if let one = compile([s]) { images!.merge(one) { a, _ in a } } } }
            lock.lock()
            for s in todo { if let image = images?[s] { cache[s] = image } else { failed.insert(s) } }
            lock.unlock()
        }
        return cached(snippets)
    }

    private func compile(_ snippets: [String]) -> [String: NSImage]? {
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // A small page with the text block at its top-left corner, one snippet per page.
            var source = """
            \\documentclass{article}
            \\usepackage{amsmath,amssymb}
            \\pagestyle{empty}
            \\hoffset=-1in \\voffset=-1in \\oddsidemargin=4pt \\topmargin=0pt \\headheight=0pt \\headsep=0pt
            \\textwidth=6in \\textheight=1.5in \\parindent=0pt \\pdfpagewidth=6.2in \\pdfpageheight=1.6in
            \\begin{document}

            """
            for s in snippets { source += "\\vspace*{4pt}" + s + "\n\\newpage\n" }
            source += "\\end{document}\n"
            let main = folder.appendingPathComponent("snippets.tex")
            try source.write(to: main, atomically: true, encoding: .utf8)
            let result = compiler.build(main: main, output: folder.appendingPathComponent("out"), allowDownloads: false, timeout: Tuning.Compile.previewTimeout)
            guard result.success, let pdf = result.pdf, let document = PDFDocument(url: pdf), document.pageCount == snippets.count else { return nil }
            var images: [String: NSImage] = [:]
            for (index, s) in snippets.enumerated() {
                if let page = document.page(at: index), let image = croppedImage(page) { images[s] = image }
            }
            return images.count == snippets.count ? images : nil
        } catch { return nil }
    }

    /// Draws the page at 4× and trims it to the ink, then puts it on a white rounded chip
    /// sized to sit in 13 pt text.
    private func croppedImage(_ page: PDFPage) -> NSImage? {
        let scale: CGFloat = 4, box = page.bounds(for: .mediaBox)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale); page.draw(with: .mediaBox, to: context)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height { for x in 0..<width where data[y * width + x] < 245 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY, let full = context.makeImage(),
              let ink = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
        let display: CGFloat = 1.35 / scale          // 10 pt TeX text shown at about 13.5 pt
        let inkSize = NSSize(width: CGFloat(ink.width) * display, height: CGFloat(ink.height) * display)
        let pad: CGFloat = 3
        let size = NSSize(width: inkSize.width + 2 * pad, height: inkSize.height + 2 * pad)
        return NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill(); NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            NSColor.separatorColor.setStroke(); NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).stroke()
            NSGraphicsContext.current?.cgContext.draw(ink, in: CGRect(x: pad, y: pad, width: inkSize.width, height: inkSize.height))
            return true
        }
    }
}

/// A read-only text view whose height follows its text, for use inside stack views.
final class AutoHeightTextView: NSTextView {
    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 400, height: 20))
        isEditable = false; isSelectable = true; drawsBackground = false
        textContainerInset = .zero; textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = false; isHorizontallyResizable = false
    }
    override var intrinsicContentSize: NSSize {
        guard let layout = layoutManager, let container = textContainer else { return super.intrinsicContentSize }
        layout.ensureLayout(for: container)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(layout.usedRect(for: container).height) + 2)
    }
    override func setFrameSize(_ size: NSSize) {
        let changed = abs(size.width - frame.width) > 0.5
        super.setFrameSize(size)
        if changed { invalidateIntrinsicContentSize() }
    }
    func show(_ text: NSAttributedString) { textStorage?.setAttributedString(text); invalidateIntrinsicContentSize() }
}
