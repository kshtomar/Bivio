import AppKit

/// The tab stops an inserted snippet leaves behind: Tab selects the next field, and Tab after the
/// last field moves past the snippet. All positions are UTF-16 offsets in the source. They follow
/// edits made inside the fields or before the snippet; an edit that cuts across a field or the
/// snippet's end makes the stops meaningless, so `adjusted` returns nil and the snippet is dropped.
struct SnippetFields: Equatable {
    var start: Int
    var fields: [NSRange]
    var exit: Int

    /// The stops after `range` (as it was before the edit) is replaced by text of `length` characters.
    func adjusted(replacing range: NSRange, with length: Int) -> SnippetFields? {
        let delta = length - range.length, end = NSMaxRange(range)
        var next = self
        if end <= start { next.start += delta } else if range.location < start { return nil }
        if range.location >= exit {} else if end <= exit { next.exit += delta } else { return nil }
        for (index, field) in fields.enumerated() {
            if range.location >= field.location && end <= NSMaxRange(field) { next.fields[index].length += delta }
            else if end <= field.location { next.fields[index].location += delta }
            else if range.location < NSMaxRange(field) { return nil }
        }
        return next
    }

    /// Where Tab (or Shift-Tab) goes from `selection`, and whether that leaves the snippet.
    /// nil when the selection is not inside the snippet, so Tab keeps its usual meaning.
    func move(from selection: NSRange, forward: Bool) -> (range: NSRange, done: Bool)? {
        let location = selection.location
        guard location >= start, location < exit, NSMaxRange(selection) <= exit else { return nil }
        if forward {
            if let field = fields.first(where: { $0.location > location }) { return (field, false) }
            return (NSRange(location: exit, length: 0), true)
        }
        if let current = fields.firstIndex(where: { $0.location <= location && NSMaxRange(selection) <= NSMaxRange($0) }) {
            return (fields[max(0, current - 1)], false)
        }
        return fields.last(where: { NSMaxRange($0) <= location }).map { ($0, false) }
    }
}

/// What Bivio knows about the shape of LaTeX commands, for Tab completion in the editor. Standard
/// commands come from a short built-in list; the rest is read from the document being edited:
/// `\newcommand` definitions, and commands the author has already used with the same number of
/// braced arguments at least twice. Nothing is stored or sent anywhere.
enum LatexCommands {
    /// Required arguments of common LaTeX and amsmath commands.
    static let standard: [String: Int] = [
        "frac": 2, "dfrac": 2, "tfrac": 2, "binom": 2, "href": 2, "textcolor": 2, "colorbox": 2,
        "sqrt": 1, "text": 1, "textbf": 1, "textit": 1, "texttt": 1, "textsc": 1, "textrm": 1, "emph": 1, "underline": 1,
        "mathbf": 1, "mathrm": 1, "mathit": 1, "mathsf": 1, "mathtt": 1, "mathbb": 1, "mathcal": 1, "mathfrak": 1, "mathscr": 1,
        "boldsymbol": 1, "operatorname": 1, "vec": 1, "hat": 1, "widehat": 1, "bar": 1, "overline": 1, "tilde": 1, "widetilde": 1,
        "dot": 1, "ddot": 1, "underbrace": 1, "overbrace": 1,
        "part": 1, "chapter": 1, "section": 1, "subsection": 1, "subsubsection": 1, "paragraph": 1,
        "label": 1, "ref": 1, "eqref": 1, "pageref": 1, "autoref": 1, "cref": 1, "Cref": 1,
        "cite": 1, "citep": 1, "citet": 1, "footnote": 1, "caption": 1, "includegraphics": 1, "url": 1,
        "input": 1, "include": 1, "usepackage": 1, "documentclass": 1, "title": 1, "author": 1, "date": 1,
        "begin": 1, "end": 1,
    ]

    /// The `\name` (letters, optionally followed by a star) that ends at `location`, backslash
    /// included. A doubled backslash is a line break, not the start of a command.
    static func command(endingAt location: Int, in text: NSString) -> NSRange? {
        guard location > 0, location <= text.length else { return nil }
        var letters = location
        if text.character(at: letters - 1) == 42 { letters -= 1 }   // *
        var first = letters
        while first > 0, isLetter(text.character(at: first - 1)) { first -= 1 }
        guard first < letters, first > 0, text.character(at: first - 1) == 92 else { return nil }
        var slashes = 0, index = first - 1
        while index >= 0, text.character(at: index) == 92 { slashes += 1; index -= 1 }
        return slashes % 2 == 1 ? NSRange(location: first - 1, length: location - first + 1) : nil
    }

    /// The command name for a `\name` range: no backslash, no star.
    static func name(of range: NSRange, in text: NSString) -> String {
        var name = text.substring(with: NSRange(location: range.location + 1, length: range.length - 1))
        if name.hasSuffix("*") { name.removeLast() }
        return name
    }

    /// How many braced arguments Tab should add after `name`, or nil to add none. A definition in
    /// the document wins over the built-in list; repeated use covers commands neither knows.
    static func arguments(for name: String, in text: NSString, skipping occurrence: NSRange? = nil) -> Int? {
        let count = definitions(in: text)[name] ?? standard[name] ?? usage(in: text, skipping: occurrence).learned[name] ?? 0
        return count > 0 ? count : nil
    }

    /// Commands starting with `prefix` (no backslash), most used in this document first, with
    /// their backslash. The occurrence being typed does not count as a use.
    static func completions(for prefix: String, in text: NSString, skipping occurrence: NSRange? = nil) -> [String] {
        let used = usage(in: text, skipping: occurrence).uses
        let names = Set(used.keys).union(standard.keys).union(definitions(in: text).keys).filter { $0.hasPrefix(prefix) }
        return names.sorted { a, b in
            let (ua, ub) = (used[a] ?? 0, used[b] ?? 0)
            if ua != ub { return ua > ub }
            if a.count != b.count { return a.count < b.count }
            return a < b
        }.prefix(40).map { "\\" + $0 }
    }

    /// Commands defined in the document and their required argument counts.
    static func definitions(in text: NSString) -> [String: Int] {
        var result: [String: Int] = [:]
        let full = NSRange(location: 0, length: text.length)
        for match in definition.matches(in: text as String, range: full) {
            let name = text.substring(with: match.range(at: 2))
            switch text.substring(with: match.range(at: 1)) {
            case "DeclarePairedDelimiter": result[name] = 1
            case "DeclareMathOperator": result[name] = 0
            default:
                var count = match.range(at: 3).location == NSNotFound ? 0 : Int(text.substring(with: match.range(at: 3))) ?? 0
                if count > 0, match.range(at: 4).location != NSNotFound { count -= 1 }   // the first argument is optional
                result[name] = count
            }
        }
        return result
    }
    private static let definition = try! NSRegularExpression(pattern:
        #"\\(newcommand|renewcommand|providecommand|DeclareRobustCommand|DeclarePairedDelimiter|DeclareMathOperator)\*?\s*\{?\s*\\([A-Za-z]+)\s*\}?(?:\s*\[\s*(\d)\s*\])?(\s*\[)?"#)

    /// How often each command appears (outside comments), and the braced-argument count it was
    /// most often used with when that happened at least twice.
    static func usage(in text: NSString, skipping occurrence: NSRange? = nil) -> (uses: [String: Int], learned: [String: Int]) {
        var uses: [String: Int] = [:], shapes: [String: [Int: Int]] = [:]
        let length = text.length
        var index = 0
        while index < length {
            let c = text.character(at: index)
            if c == 37 {   // % comment: skip to the end of the line
                while index < length, text.character(at: index) != 10 { index += 1 }
                continue
            }
            guard c == 92, index + 1 < length else { index += 1; continue }
            var end = index + 1
            while end < length, isLetter(text.character(at: end)) { end += 1 }
            if end == index + 1 { index += 2; continue }   // \\, \{, \% and other control symbols
            let name = text.substring(with: NSRange(location: index + 1, length: end - index - 1))
            if end < length, text.character(at: end) == 42 { end += 1 }
            if let skip = occurrence, skip.location == index { index = end; continue }
            uses[name, default: 0] += 1
            let groups = braceGroups(after: end, in: text)
            if groups > 0 { shapes[name, default: [:]][groups, default: 0] += 1 }
            index = end
        }
        var learned: [String: Int] = [:]
        for (name, counts) in shapes where counts.values.reduce(0, +) >= 2 {
            learned[name] = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
        }
        return (uses, learned)
    }

    /// The number of complete `{…}` groups directly after `location`.
    static func braceGroups(after location: Int, in text: NSString, limit: Int = 9) -> Int {
        var count = 0, index = location
        while count < limit, index < text.length, text.character(at: index) == 123 {
            var depth = 0, cursor = index, closed = false
            while cursor < text.length {
                let c = text.character(at: cursor)
                if c == 92 { cursor += 2; continue }
                if c == 123 { depth += 1 } else if c == 125 { depth -= 1; if depth == 0 { closed = true; break } }
                cursor += 1
            }
            guard closed else { break }
            count += 1; index = cursor + 1
        }
        return count
    }

    static func isLetter(_ c: unichar) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
}
