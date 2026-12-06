import Foundation

extension Reconstructor {

    func listLabel(_ l: TextLine) -> (label: String, textX: Double, ordered: Bool)? {
        let ws = l.words
        guard ws.count >= 2 else { return nil }
        let w0 = ws[0]
        let t = w0.text
        let gap = ws[1].left - w0.right
        guard gap > 0.4 * l.size, gap < 3 * l.size else { return nil }
        let (left, _) = columnBounds(l)
        // Labels are indented; a line that starts at the margin with "Q." is text.
        guard ws[1].left - left > 0.9 * m.size, w0.left > left + 0.5 * m.size else { return nil }
        if Symbols.listBullets.contains(t) { return (t, ws[1].left, false) }
        if t.range(of: #"^(\(?([0-9]{1,3}|[a-z]|[ivxlc]{1,5}|[A-Z])[\.\)]|\(([0-9]{1,3}|[a-z]|[ivxlc]{1,5}|[A-Z])\))$"#, options: .regularExpression) != nil {
            // Not a numbered heading or an equation number.
            if headingNumber(l) != nil && boldFraction(l) > 0.8 { return nil }
            return (t, ws[1].left, true)
        }
        return nil
    }

    func equationNumber(_ l: TextLine) -> (String, Int)? {
        let ws = l.words
        guard let last = ws.last else { return nil }
        let (_, right) = columnBounds(l)
        guard last.right > right - 2.5 else { return nil }
        let t = last.text
        guard t.range(of: #"^\(([0-9]+(\.[0-9]+)*[a-z]?|[A-Z]?\.?[0-9]+|[*†‡∗]+|[a-zA-Z0-9.′']{1,6})\)$"#, options: .regularExpression) != nil else { return nil }
        if ws.count >= 2 {
            guard last.left - ws[ws.count - 2].right > 0.9 * l.size else { return nil }
        }
        return (String(t.dropFirst().dropLast()), ws.count - 1)
    }

    func isDisplayLine(_ l: TextLine) -> Bool {
        if listLabel(l) != nil { return false }
        if isCaptionStart(l, words: ["Figure", "Fig.", "Table", "FIGURE", "TABLE"]) { return false }
        // A line of prose with a formula in it is not a display.
        let proseWords = l.words.filter { w in
            w.glyphs.count >= 2 && w.glyphs.allSatisfy { !layout.isMathGlyph($0) && ($0.text.first?.isLetter ?? false) && abs($0.y - l.baseline) < 0.5 }
        }.count
        if proseWords >= 4 { return false }
        let hasNumber = equationNumber(l) != nil && l.words.count >= 2
        let mf = mathFraction(l)
        let big = l.glyphs.contains { layout.style($0).math == .bigSymbols }
        guard mf >= 0.18 || big || (hasNumber && mf > 0) else { return false }
        let indent = indentOf(l)
        if hasNumber { return true }
        if indent > max(1.25 * m.parIndent, 2.2 * m.size) { return true }
        return false
    }

    /// A code line without its line number (listings put numbers left of the code).
    func codeContent(_ l: TextLine) -> (number: String?, glyphs: [Glyph]) {
        let ws = l.words
        guard let w0 = ws.first else { return (nil, l.glyphs) }
        let t = w0.text
        if t.allSatisfy({ $0.isNumber }) {
            let monoNum = w0.glyphs.allSatisfy { layout.style($0).mono }
            let small = (w0.glyphs.first?.size ?? l.size) < 0.9 * (ws.count > 1 ? (ws[1].glyphs.first?.size ?? l.size) : l.size) || !monoNum
            if ws.count == 1 { return small ? (t, []) : (nil, l.glyphs) }
            let gap = ws[1].left - w0.right
            if (small && gap > 0.4 * l.size) || (gap > 0.9 * l.size && !monoNum) {
                return (t, Array(l.glyphs.dropFirst(w0.range.count)))
            }
        }
        return (nil, l.glyphs)
    }

    func isCodeLine(_ l: TextLine) -> Bool {
        let gs = codeContent(l).glyphs
        guard gs.count >= 1 else { return false }
        let mono = gs.filter { layout.style($0).mono }.count
        return Double(mono) / Double(gs.count) >= 0.85
    }

    // MARK: The state machine

    func classify(_ flow: [FlowItem]) {
        var i = 0
        var parts: [ParagraphPart] = []
        var paraIndent = false
        var paraAlign = Align.justified
        var paraPage = 0, paraTop = 0.0
        var prevLine: TextLine?          // last line of the current paragraph's text
        var prevBottom: (page: Int, y: Double, col: Int)?
        var sawContent = false

        func flush() {
            guard !parts.isEmpty else { return }
            let e = Element(.paragraph(parts: parts, indent: paraIndent, align: paraAlign), page: paraPage, top: paraTop)
            elements.append(e)
            parts = []; prevLine = nil; paraAlign = .justified
        }
        func append(_ l: TextLine) {
            if case .text(var ls)? = parts.last {
                ls.append(l); parts[parts.count - 1] = .text(ls)
            } else { parts.append(.text([l])) }
            prevLine = l
        }
        func lines(from k: Int) -> [TextLine] {
            var out: [TextLine] = []
            var j = k
            while j < flow.count { if case .line(let l) = flow[j] { out.append(l) }; j += 1 }
            return out
        }

        var pendingBreak = false
        while i < flow.count {
            switch flow[i] {
            case .pageEnd(let p):
                // A page that ends well above the bottom of the text block, before a heading or a new
                // paragraph, was ended on purpose (\clearpage).
                if p + 1 < layout.pages.count, endsEarly(p) { pendingBreak = true }
                i += 1
                continue
            case .object(let e):
                // A float, or a centred table or framed box that follows text: part of the paragraph
                // flow, as LaTeX reads an environment with no blank line before it (a blank line would
                // add \partopsep above a centred environment).
                var inFlow = e.isFloat
                switch e.kind { case .table, .framed: inFlow = true; default: break }
                if !parts.isEmpty && inFlow {
                    parts.append(.float(e))
                } else {
                    flush()
                    elements.append(e)
                }
                i += 1
                continue
            case .line(let l):
                // Title block at the top of the first page.
                if !sawContent && l.page <= 1 && titleElement == nil {
                    if let n = detectTitle(flow, at: i) { i += n; sawContent = true; continue }
                }
                sawContent = true
                let gapAbove: Double = {
                    guard let pb = prevBottom, pb.page == l.page, pb.col == l.column else { return 0 }
                    return pb.y - l.baseline
                }()

                // Abstract.
                if l.text.range(of: #"^(Abstract|ABSTRACT|Summary)\.?$"#, options: .regularExpression) != nil {
                    flush()
                    let (e, n) = collectAbstract(flow, at: i)
                    elements.append(e); i += n
                    if case .line(let last)? = (i - 1 < flow.count ? flow[i - 1] : nil) { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                if pendingBreak {
                    pendingBreak = false
                    let indent = indentOf(l)
                    let startsNew = isHeadingCandidate(l) || (indent > 0.45 * m.parIndent && indent < 2.2 * m.parIndent) || parts.isEmpty
                    if startsNew {
                        flush()
                        elements.append(Element(.newpage, page: l.page, top: l.box.maxY))
                    }
                }
                // Headings.
                if isHeadingCandidate(l), !isDisplayLine(l), listLabel(l) == nil || headingNumber(l) != nil {
                    let (consumed, handled) = handleHeading(flow, at: i, gapAbove: gapAbove, flush: flush)
                    if handled {
                        i += consumed
                        if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                        continue
                    }
                }

                // Display math.
                if isDisplayLine(l) {
                    let (block, n) = collectDisplay(flow, at: i)
                    if parts.isEmpty { paraIndent = false; paraPage = l.page; paraTop = l.box.maxY }
                    parts.append(.display(block))
                    prevLine = nil
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // Lists.
                if listLabel(l) != nil {
                    // A blank line before a list adds \partopsep to the space above it.
                    if !parts.isEmpty, gapAbove - m.baselineSkip > topsep + 1 { flush() }
                    let (list, n) = collectList(flow, at: i)
                    if parts.isEmpty { paraIndent = false; paraPage = l.page; paraTop = l.box.maxY }
                    if case .text? = parts.last, let pl = prevLine, !isFullWidth(pl) || gapAbove > 1.5 * m.baselineSkip {
                        // The text before ended its paragraph; a list still belongs to it in LaTeX.
                    }
                    parts.append(.list(list))
                    prevLine = nil
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // Code.
                if isCodeLine(l) && (l.words.count > 0) && !isInsideParagraphLine(l) {
                    let (code, n) = collectCode(flow, at: i)
                    // Right after text with no blank line in between (no \partopsep): part of the paragraph.
                    if case .text? = parts.last, gapAbove > 0, gapAbove - m.baselineSkip < topsep + 1 {
                        parts.append(.code(code)); prevLine = nil
                    } else {
                        flush()
                        elements.append(Element(.code(code), page: l.page, top: l.box.maxY))
                    }
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // A quotation: lines indented on both sides that share their left edge.
                if let n = quoteBlock(flow, at: i), n > 0 {
                    flush()
                    var ls: [TextLine] = []
                    for k in i..<(i + n) { if case .line(let q) = flow[k] { ls.append(q) } }
                    elements.append(Element(.paragraph(parts: [.text(ls)], indent: false, align: .quote), page: l.page, top: l.box.maxY))
                    i += n
                    prevBottom = (ls.last!.page, ls.last!.baseline, ls.last!.column)
                    continue
                }

                // Centred lines (a center environment).
                if isCentered(l) && !isFullWidth(l) && mathFraction(l) < 0.5 {
                    let continuing = prevLine != nil && paraAlign == .center && gapAbove < 1.6 * m.baselineSkip
                    if !continuing {
                        flush()
                        paraAlign = .center; paraIndent = false; paraPage = l.page; paraTop = l.box.maxY
                    }
                    append(l)
                    prevBottom = (l.page, l.baseline, l.column)
                    i += 1
                    continue
                }
                if paraAlign == .center { flush() }

                // Paragraph text.
                let indent = indentOf(l)
                let indented = indent > 0.45 * m.parIndent && indent < 2.2 * m.parIndent
                var newPara = parts.isEmpty
                if !newPara {
                    if indented { newPara = true }
                    else if gapAbove > 1.55 * m.baselineSkip, case .text? = parts.last { newPara = true }
                    else if case .code? = parts.last, gapAbove - m.baselineSkip > topsep + 1 { newPara = true }
                    else if let pl = prevLine, case .text? = parts.last, !m.raggedRight, !isFullWidth(pl),
                            pl.page == l.page || true {
                        // The previous line ended short: its paragraph ended there.
                        newPara = true
                    }
                }
                if newPara {
                    // Evidence for the paragraph style: indented first lines, or flush ones after a gap.
                    if !parts.isEmpty || prevBottom != nil {
                        if indented { indentEvidence += 1 }
                        // Between two prose paragraphs only (headings, displays and floats have space of their own).
                        else if gapAbove > 1.3 * m.baselineSkip, gapAbove < 3 * m.baselineSkip, case .text? = parts.last,
                                let pl = prevLine, pl.page == l.page, !isFullWidth(pl) { parskipGaps.append(gapAbove - m.baselineSkip) }
                    }
                    flush()
                    paraIndent = indented
                    paraPage = l.page; paraTop = l.box.maxY
                }
                append(l)
                prevBottom = (l.page, l.baseline, l.column)
                i += 1
            }
        }
        flush()
        _ = lines(from: 0)
    }

    /// \topsep of the standard classes (8, 9 and 10pt for 10, 11 and 12pt), in bp.
    var topsep: Double { Double(m.classSize <= 10 ? 8 : m.classSize == 11 ? 9 : 10) * 72 / 72.27 }

    /// How many lines from `start` form a quotation (quote environment): two or more lines with the
    /// same left edge, indented on both sides, the right side flush except on the last line.
    func quoteBlock(_ flow: [FlowItem], at start: Int) -> Int? {
        guard case .line(let first) = flow[start] else { return nil }
        let (left, right) = columnBounds(first)
        let indent = first.left - left
        guard indent > 1.2 * m.size, indent < 6 * m.size, right - first.right > 1.2 * m.size, mathFraction(first) < 0.3 else { return nil }
        var n = 1
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j], l.page == first.page, abs(l.left - first.left) < 0.8 || (l.left - first.left > 0.8 * m.size && l.left - first.left < 2.2 * m.size) {
            if l.right > right - 1.2 * m.size { break }   // back to full width
            n += 1; j += 1
        }
        guard n >= 2 else { return nil }
        // Not centred lines: those have different left edges.
        var rights: [Double] = []
        for k in start..<(start + n) { if case .line(let l) = flow[k] { rights.append(l.right) } }
        let flushRight = rights.dropLast().allSatisfy { abs($0 - rights[0]) < 1.5 }
        return flushRight ? n : nil
    }

    /// The page's content stops more than a quarter of the text block above its bottom.
    func endsEarly(_ p: Int) -> Bool {
        let page = layout.pages[p]
        var lowest = Double.infinity
        for l in page.lines { lowest = min(lowest, l.box.minY) }
        for r in page.regions { lowest = min(lowest, r.box.minY) }
        for r in page.rules { lowest = min(lowest, r.box.minY) }
        guard lowest.isFinite else { return false }
        let height = m.top - m.bottom
        return lowest - m.bottom > 0.25 * height
    }

    /// A monospace line inside running text (a \texttt word that fills a line) is not a code block.
    private func isInsideParagraphLine(_ l: TextLine) -> Bool {
        let (left, _) = columnBounds(l)
        return abs(l.left - left) < 0.5 && isFullWidth(l) && l.words.count > 6 && monoFraction(l) < 0.95
    }

    // MARK: Title

    private func isDateLike(_ s: String) -> Bool {
        let months = "January|February|March|April|May|June|July|August|September|October|November|December|Jan\\.|Feb\\.|Mar\\.|Apr\\.|Jun\\.|Jul\\.|Aug\\.|Sep\\.|Sept\\.|Oct\\.|Nov\\.|Dec\\."
        return s.range(of: "(\(months))", options: .regularExpression) != nil
            || s.range(of: #"^\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}$"#, options: .regularExpression) != nil
            || s.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil
    }

    func detectTitle(_ flow: [FlowItem], at start: Int) -> Int? {
        var ls: [TextLine] = []
        var j = start
        while j < flow.count, case .line(let l) = flow[j], l.page == {
            if case .line(let f) = flow[start] { return f.page }; return 0 }() {
            if l.text.range(of: #"^(Abstract|ABSTRACT)\.?$"#, options: .regularExpression) != nil { break }
            if headingNumber(l) != nil && isHeadingCandidate(l) && l.size < 1.6 * m.size { break }
            if isDisplayLine(l) { break }
            let centered = isCentered(l) || (l.size > 1.25 * m.size && isFullWidth(l))
            if !centered { break }
            ls.append(l); j += 1
            if ls.count > 14 { break }
        }
        guard !ls.isEmpty, let maxSize = ls.map({ $0.size }).max(), maxSize > 1.2 * m.size else { return nil }
        // The title: the first lines at the largest size.
        guard let ti = ls.firstIndex(where: { abs($0.size - maxSize) < 0.3 }) else { return nil }
        var titleLines: [TextLine] = []
        var k = ti
        while k < ls.count && abs(ls[k].size - maxSize) < 0.3 { titleLines.append(ls[k]); k += 1 }
        var rest = Array(ls[k...])
        var date: [TextLine]? = nil
        if let last = rest.last, isDateLike(last.text) { date = [last]; rest.removeLast() }
        // Authors: split each row at wide gaps; stack rows under the author whose column they share.
        var authors: [[[TextLine]]] = []
        var columns: [(Double, Double)] = []
        for row in rest {
            var groups: [[Glyph]] = [[]]
            var lastEnd = -Double.infinity
            for g in row.glyphs {
                if !groups[groups.count - 1].isEmpty && g.x - lastEnd > 2.6 * row.size { groups.append([]) }
                groups[groups.count - 1].append(g)
                lastEnd = max(lastEnd, g.advance)
            }
            for gs in groups where !gs.isEmpty {
                let sub = subLine(row, gs)
                if let ci = columns.firstIndex(where: { abs(($0.0 + $0.1) / 2 - sub.box.midX) < 30 }),
                   authors.count > ci, let lastRow = authors[ci].last?.last, lastRow.baseline - sub.baseline < 3.2 * m.baselineSkip {
                    authors[ci].append([sub])
                } else {
                    columns.append((sub.box.minX, sub.box.maxX))
                    authors.append([[sub]])
                }
            }
        }
        let e = Element(.title(title: titleLines, authors: authors, date: date), page: titleLines[0].page, top: titleLines[0].box.maxY)
        titleElement = e
        elements.append(e)
        for l in ls { l.used = true }
        stats["title", default: 0] += 1
        return j - start
    }

    // MARK: Abstract

    private func collectAbstract(_ flow: [FlowItem], at start: Int) -> (Element, Int) {
        guard case .line(let head) = flow[start] else { return (Element(.abstract([]), page: 0, top: 0), 1) }
        var paras: [[TextLine]] = []
        var j = start + 1
        var prev = head
        while j < flow.count, case .line(let l) = flow[j] {
            if isHeadingCandidate(l) && (headingNumber(l) != nil || l.size > 1.1 * m.size) { break }
            if l.page != prev.page && !paras.isEmpty { /* abstracts rarely cross pages */ }
            if l.page == prev.page && prev.baseline - l.baseline > 2.4 * m.baselineSkip { break }
            let (left, _) = columnBounds(l)
            if l.left < left + 0.5 && !paras.isEmpty && head.size < m.size + 0.3 && isCentered(head) && l.size >= m.size - 0.2 { break }
            let indented = paras.isEmpty || (l.left - (paras.last!.first!.left) > 0.5 * m.size && !paras.last!.isEmpty
                                              && (prev.right < (paras.last!.map { $0.right }.max() ?? 0) - 1.5 * l.size))
            if paras.isEmpty || indented && l.left > paras[0].map({ $0.left }).min()! + 0.4 * l.size { paras.append([l]) }
            else { paras[paras.count - 1].append(l) }
            prev = l
            j += 1
        }
        stats["abstract", default: 0] += 1
        return (Element(.abstract(paras), page: head.page, top: head.box.maxY), j - start)
    }

    // MARK: Headings

    private func handleHeading(_ flow: [FlowItem], at i: Int, gapAbove: Double, flush: () -> Void) -> (Int, Bool) {
        guard case .line(let l) = flow[i] else { return (0, false) }
        let text = l.text
        // "Chapter 3" followed by the chapter title.
        if text.range(of: #"^(Chapter|CHAPTER|Appendix|APPENDIX)\s+([0-9]+|[A-Z]|[IVXLC]+)$"#, options: .regularExpression) != nil,
           i + 1 < flow.count, case .line(let t) = flow[i + 1], t.size >= m.size * 1.3 {
            flush()
            var titleLines = [t]
            var n = 2
            if i + 2 < flow.count, case .line(let t2) = flow[i + 2], abs(t2.size - t.size) < 0.3, t.baseline - t2.baseline < 1.6 * t.size {
                titleLines.append(t2); n = 3
            }
            hasChapters = true
            let e = Element(.heading(level: 0, numbered: true, lines: titleLines), page: l.page, top: l.box.maxY)
            e.number = l.words.last?.text
            e.label = "chap:" + slug(e.number ?? "")
            if text.hasPrefix("Appendix") || text.hasPrefix("APPENDIX") { e.label = "app:" + slug(e.number ?? "") ; e.floatSpec = "appendix" }
            elements.append(e)
            return (n, true)
        }
        // Run-in paragraph heading: bold words, a wide gap, then ordinary text.
        let ws = l.words
        if l.size < 1.08 * m.size, boldFraction(l) < 0.85 || ws.count > 1 {
            var k = 0
            while k < ws.count && ws[k].glyphs.allSatisfy({ layout.style($0).bold || layout.style($0).math != nil }) { k += 1 }
            if k > 0 && k < ws.count && ws[k].left - ws[k - 1].right > 0.8 * l.size && abs(indentOf(l)) < 1 {
                return (0, false)   // handled as a paragraph with a run-in title by the writer
            }
        }
        if boldFraction(l) <= 0.85 && l.size <= 1.12 * m.size { return (0, false) }
        // A heading is short and has space after it.
        var heading = [l]
        var n = 1
        if i + 1 < flow.count, case .line(let next) = flow[i + 1], next.page == l.page,
           headingKey(next) == headingKey(l), l.baseline - next.baseline < 1.5 * l.size, headingNumber(next) == nil {
            heading.append(next); n = 2
        }
        let after: TextLine? = {
            if i + n < flow.count, case .line(let a) = flow[i + n] { return a }
            return nil
        }()
        if let a = after, a.page == l.page, a.column == heading.last!.column {
            let gap = heading.last!.baseline - a.baseline
            let isLarge = l.size > 1.12 * m.size
            if !isLarge && gap < 1.25 * m.baselineSkip && headingNumber(l) == nil { return (0, false) }
        }
        if heading.count == 1 && isFullWidth(l) && headingNumber(l) == nil && l.size < 1.12 * m.size { return (0, false) }
        flush()
        let num = headingNumber(l)
        let level = headingLevel(l, number: num?.0)
        var lines = heading
        if let (_, rest) = num { lines[0] = subLine(l, rest) }
        let lower = heading.map { $0.text }.joined(separator: " ").lowercased()
        if num == nil, ["contents", "table of contents", "list of figures", "list of tables"].contains(lower) {
            let kind = lower.contains("figures") ? "listoffigures" : lower.contains("tables") ? "listoftables" : "tableofcontents"
            var j = i + n
            while j < flow.count, case .line(let t) = flow[j] {
                let last = t.words.last?.text ?? ""
                let isEntry = last.range(of: #"^([0-9]+|[ivxlc]+)$"#, options: .regularExpression) != nil || t.text.contains(". . .")
                if !isEntry { break }
                j += 1
            }
            elements.append(Element(.toc(kind), page: l.page, top: l.box.maxY))
            stats["toc", default: 0] += 1
            return (j - i, true)
        }
        if num == nil, ["references", "bibliography", "works cited", "literature"].contains(lower) {
            let (e, consumed) = collectBibliography(flow, at: i + n, heading: heading)
            elements.append(e)
            return (n + consumed, true)
        }
        let e = Element(.heading(level: level, numbered: num != nil, lines: lines), page: l.page, top: l.box.maxY)
        e.number = num?.0
        if let nm = num?.0 { e.label = (level <= 1 ? "sec:" : "subsec:") + slug(nm) }
        elements.append(e)
        stats["headings", default: 0] += 1
        return (n, true)
    }

    private func collectBibliography(_ flow: [FlowItem], at start: Int, heading: [TextLine]) -> (Element, Int) {
        var items: [(String, [TextLine])] = []
        var j = start
        while j < flow.count, case .line(let l) = flow[j] {
            if isHeadingCandidate(l) && (l.size > 1.1 * m.size || headingNumber(l) != nil) { break }
            let ws = l.words
            if let w0 = ws.first, w0.text.range(of: #"^\[[^\]]{1,12}\]$"#, options: .regularExpression) != nil, ws.count > 1 {
                let rest = ws[1...].flatMap { Array($0.glyphs) }
                items.append((String(w0.text.dropFirst().dropLast()), [subLine(l, rest)]))
            } else if !items.isEmpty {
                items[items.count - 1].1.append(l)
            } else { break }
            j += 1
        }
        for (k, it) in items.enumerated() { bibLabels["[\(it.0)]"] = "ref\(k + 1)" }
        stats["bibitems", default: 0] += items.count
        return (Element(.bibliography(heading: heading, items: items.map { (label: $0.0, lines: $0.1) }), page: heading[0].page, top: heading[0].box.maxY), j - start)
    }

    // MARK: Displays

    private func collectDisplay(_ flow: [FlowItem], at start: Int) -> (DisplayBlock, Int) {
        guard case .line(let first) = flow[start] else { fatalError() }
        var ls = [first]
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j], l.page == first.page, l.column == first.column {
            let prev = ls.last!
            let gap = prev.box.minY - l.box.maxY
            let displayish = isDisplayLine(l) || (mathFraction(l) > 0.5 && indentOf(l) > 1.5 * m.size && l.glyphs.count < 30)
            // A denominator can consist entirely of upright digits, which are not classified as
            // math-font glyphs. A nearby fraction rule with a numerator already in this display
            // is geometric evidence that those digits belong to the same equation.
            let denominator = l.glyphs.count <= 60 && indentOf(l) > 2 * m.size && layout.pages[first.page].rules.enumerated().contains { index, rule in
                guard rule.horizontal, !(consumedRules[first.page]?.contains(index) ?? false),
                      rule.length < 0.9 * m.textWidth,
                      l.box.minX >= rule.box.minX - 2, l.box.maxX <= rule.box.maxX + 2,
                      rule.y >= l.box.maxY - 0.5, rule.y - l.box.maxY < 1.1 * m.size else { return false }
                return ls.contains { line in line.glyphs.contains { glyph in
                    glyph.box.midX >= rule.box.minX - 1 && glyph.box.midX <= rule.box.maxX + 1
                        && glyph.box.minY >= rule.y - 0.5 && glyph.box.minY - rule.y < 1.3 * m.size
                } }
            }
            if denominator { ls.append(l); j += 1; continue }
            if displayish && gap < 1.6 * m.baselineSkip { ls.append(l); j += 1; continue }
            // Pieces of the same formula (limits, denominators) sit tight under it.
            if gap < 0.25 * m.size && mathFraction(l) > 0.3 && indentOf(l) > 2 * m.size { ls.append(l); j += 1; continue }
            break
        }
        var box = Box.empty
        for l in ls { box = box.union(l.box) }
        let page = layout.pages[first.page]
        var rules: [Rule] = []
        for (ri, r) in page.rules.enumerated() where r.horizontal && !(consumedRules[first.page]?.contains(ri) ?? false) {
            if box.expanded(1.5).contains(r.box) && r.length < box.width + 2 { rules.append(r); consumedRules[first.page, default: []].insert(ri) }
        }
        // Equation numbers at the right margin.
        var numbers: [(String, Double)] = []
        var lineGlyphs: [(TextLine, [Glyph])] = []
        for l in ls {
            if let (num, wi) = equationNumber(l), l.words.count >= 2 {
                numbers.append((num, l.baseline))
                let keep = l.words[..<wi].flatMap { Array($0.glyphs) }
                lineGlyphs.append((l, keep))
            } else {
                lineGlyphs.append((l, l.glyphs))
            }
        }
        // Rows: lines with a relation on their own baseline or a number, not inside a fraction.
        func insideFraction(_ l: TextLine) -> Bool {
            rules.contains { r in l.box.xOverlap(r.box) > 0.8 && l.box.minX >= r.box.minX - 2 && l.box.maxX <= r.box.maxX + 2
                && abs(l.baseline - r.y) < 1.4 * l.size }
        }
        let displaySize = ls.map { $0.size }.max() ?? m.size
        // Big delimiters (a cases brace, a matrix's parentheses): lines beside them are their rows.
        let bigDelims = ls.flatMap { $0.glyphs }.filter { g in
            (g.piece || layout.style(g).math == .bigSymbols) && g.box.height > 1.8 * g.size
                && g.text.first.map { Symbols.delimiters.contains($0) } == true
        }
        func besideDelimiter(_ l: TextLine) -> Bool {
            bigDelims.contains { d in
                guard d.box.minY < l.baseline, d.box.maxY > l.baseline + 0.3 * l.size else { return false }
                let opener = "([{⟨⌊⌈".contains(d.text.first!)
                // Every glyph of the line is on the inner side of the delimiter.
                return opener ? l.glyphs.allSatisfy { $0.x >= d.box.maxX - 0.5 || $0.order == d.order }
                              : l.glyphs.allSatisfy { $0.advance <= d.box.minX + 0.5 || $0.order == d.order }
            }
        }
        let rowLines = lineGlyphs.filter { (l, gs) in
            if besideDelimiter(l) && !numbers.contains(where: { abs($0.1 - l.baseline) < 0.5 }) { return false }
            if numbers.contains(where: { abs($0.1 - l.baseline) < 0.5 }) { return true }
            // Limits and scripts are set smaller than the rows they belong to.
            if l.size < 0.9 * displaySize { return false }
            if insideFraction(l) { return false }
            return gs.contains { g in abs(g.y - l.baseline) < 0.5 && g.size > 0.9 * l.size
                && (g.text.first.flatMap { Symbols.math[$0] }?.cls == .rel) }
        }.map { $0.0 }
        if ProcessInfo.processInfo.environment["PDF2TEX_DEBUG"] != nil {
            FileHandle.standardError.write("display p\(first.page + 1): lines=\(ls.map { "[\($0.text)] s=\($0.size.fmt()) y=\($0.baseline.fmt())" }) rows=\(rowLines.map { $0.text }) numbers=\(numbers.map { $0.0 })\n".data(using: .utf8)!)
        }
        var rows: [DisplayRow] = []
        if rowLines.count <= 1 {
            rows = [DisplayRow(glyphs: lineGlyphs.flatMap { $0.1 }, number: numbers.first?.0, alignX: nil)]
        } else {
            var buckets = [[Glyph]](repeating: [], count: rowLines.count)
            for (l, gs) in lineGlyphs {
                for g in gs {
                    let y = g.box.midY
                    let k = rowLines.indices.min { abs(rowLines[$0].baseline + 0.3 * rowLines[$0].size - y) < abs(rowLines[$1].baseline + 0.3 * rowLines[$1].size - y) }!
                    buckets[k].append(g)
                }
                _ = l
            }
            for (k, rl) in rowLines.enumerated() {
                let num = numbers.first { abs($0.1 - rl.baseline) < 0.5 }?.0
                let rel = buckets[k].filter { abs($0.y - rl.baseline) < 0.5 && ($0.text.first.flatMap { Symbols.math[$0] }?.cls == .rel) }
                    .min { $0.x < $1.x }
                rows.append(DisplayRow(glyphs: buckets[k], number: num, alignX: rel?.x))
            }
        }
        for l in ls { l.used = true }
        stats["displays", default: 0] += 1
        return (DisplayBlock(rows: rows, rules: rules, box: box), j - start)
    }

    // MARK: Lists

    private func collectList(_ flow: [FlowItem], at start: Int) -> (ListBlock, Int) {
        guard case .line(let first) = flow[start], let lab = listLabel(first) else { fatalError() }
        let root = ListBlock(kind: lab.ordered ? .enumerate : .itemize, textX: lab.textX, level: 1)
        var stack: [ListBlock] = [root]
        var j = start
        var prev: TextLine?
        while j < flow.count, case .line(let l) = flow[j] {
            if let p = prev, p.page == l.page, p.column == l.column, p.baseline - l.baseline > 2.2 * m.baselineSkip { break }
            if let lb = listLabel(l) {
                // Level by text position.
                if lb.textX < root.textX - 1.5 { break }
                while stack.count > 1 && lb.textX < stack.last!.textX - 1.5 { stack.removeLast() }
                if lb.textX > stack.last!.textX + 1.5 {
                    let child = ListBlock(kind: lb.ordered ? .enumerate : .itemize, textX: lb.textX, level: stack.count + 1)
                    if let parentItem = stack.last!.items.last { parentItem.children.append(child) }
                    stack.append(child)
                }
                let rest = l.words.dropFirst().flatMap { Array($0.glyphs) }
                stack.last!.items.append(ListItem(label: lb.label, lines: [subLine(l, rest)]))
                prev = l; j += 1
                continue
            }
            // Continuation of the current item: starts at an item text position.
            if let level = stack.lastIndex(where: { abs($0.textX - l.left) < 1.6 }), let item = stack[level].items.last {
                while stack.count > level + 1 { stack.removeLast() }
                if item.children.isEmpty { item.lines.append(l) } else { break }
                prev = l; j += 1
                continue
            }
            break
        }
        stats["lists", default: 0] += 1
        return (root, j - start)
    }

    // MARK: Code

    private func collectCode(_ flow: [FlowItem], at start: Int) -> (CodeBlock, Int) {
        guard case .line(let first) = flow[start] else { fatalError() }
        var ls = [first]
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j] {
            let prev = ls.last!
            if l.page == prev.page && prev.baseline - l.baseline > 3.5 * max(m.baselineSkip, l.size * 1.2) { break }
            if isCodeLine(l) { ls.append(l); j += 1; continue }
            // A numbered empty line between code lines.
            if codeContent(l).glyphs.isEmpty, j + 1 < flow.count, case .line(let n) = flow[j + 1], isCodeLine(n) { ls.append(l); j += 1; continue }
            break
        }
        let code = CodeBlock(lines: ls)
        let page = layout.pages[first.page]
        let box = ls.filter { $0.page == first.page }.flatMap { codeContent($0).glyphs }.reduce(Box.empty) { $0.union($1.box) }
        code.frame = page.frames.first { $0.contains(box, tolerance: 2) }
        if let f = code.frame {
            for (i, r) in page.rules.enumerated() where f.expanded(1).contains(r.box) { consumedRules[first.page, default: []].insert(i) }
        }
        code.background = page.backgrounds.first { $0.bounds.expanded(2).contains(Point(box.midX, box.midY)) }?.fill
        code.numbered = ls.contains { codeContent($0).number != nil }
        stats["code", default: 0] += 1
        return (code, j - start)
    }
}
