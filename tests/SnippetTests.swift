import AppKit

/// Covers Sources/Snippets.swift: which commands Tab completes and with how many braces, and how
/// snippet tab stops follow edits.
func runSnippetTests(_ t: TestReport) throws {
    let ns = { (s: String) in s as NSString }
    func command(_ s: String) -> String? {
        LatexCommands.command(endingAt: (s as NSString).length, in: ns(s)).map { (s as NSString).substring(with: $0) }
    }
    try require(command("Ratio \\frac") == "\\frac" && command("\\section*") == "\\section*" && command("a\\b") == "\\b", "Command before the cursor")
    try require(command("\\\\frac") == nil && command("\\") == nil && command("frac") == nil && command("\\frac ") == nil && command("\\\\\\frac") == "\\frac", "Escaped backslash or plain word")
    t.pass("Finds the \\command before the cursor, ignoring line breaks (\\\\), plain words and trailing spaces")

    try require(LatexCommands.arguments(for: "frac", in: "") == 2 && LatexCommands.arguments(for: "sqrt", in: "") == 1 && LatexCommands.arguments(for: "alpha", in: "") == nil, "Standard counts")
    t.pass("Standard commands: \\frac takes two arguments, \\sqrt one, \\alpha none")

    let defined = """
    \\newcommand{\\norm}[1]{\\lVert#1\\rVert}
    \\newcommand\\pair[2]{(#1,#2)}
    \\newcommand{\\opt}[2][x]{#1#2}
    \\newcommand{\\R}{\\mathbb{R}}
    \\renewcommand{\\vec}[2]{#1#2}
    \\DeclarePairedDelimiter{\\abs}{\\lvert}{\\rvert}
    \\DeclareMathOperator{\\Tr}{Tr}
    """ as NSString
    let counts = ["norm": 1, "pair": 2, "opt": 1, "abs": 1, "vec": 2].allSatisfy { LatexCommands.arguments(for: $0.key, in: defined) == $0.value }
    try require(counts && LatexCommands.arguments(for: "R", in: defined) == nil && LatexCommands.arguments(for: "Tr", in: defined) == nil, "Definitions")
    t.pass("Document definitions set argument counts (optional first argument excluded) and override the built-in list")

    let used = "$\\inner{a}{b} + \\inner{c}{d}$ \\once{x} % \\noted{a} \\noted{b}\n\\mixed{a} \\mixed{a}{b} \\mixed{c}" as NSString
    try require(LatexCommands.arguments(for: "inner", in: used) == 2, "Repeated use")
    try require(LatexCommands.arguments(for: "once", in: used) == nil && LatexCommands.arguments(for: "noted", in: used) == nil, "Single or commented use")
    try require(LatexCommands.arguments(for: "mixed", in: used) == 1, "Most common shape")
    t.pass("Commands used twice with the same braces are learned; single or commented-out uses are not")

    try require(LatexCommands.braceGroups(after: 0, in: "{a}{b{c}}x") == 2 && LatexCommands.braceGroups(after: 0, in: "{a}{b") == 1 && LatexCommands.braceGroups(after: 0, in: "{\\}}{x}") == 2, "Brace groups")
    t.pass("Counts balanced brace groups, including escaped braces and unfinished groups")

    let doc = "\\frac{a}{b} \\frac{c}{d} \\frametitle{T} \\fr" as NSString
    let partial = LatexCommands.command(endingAt: doc.length, in: doc)!
    let list = LatexCommands.completions(for: "fr", in: doc, skipping: partial)
    try require(list.first == "\\frac" && list.contains("\\frametitle") && !list.contains("\\fr"), "Completion order: \(list)")
    t.pass("Completions rank this document's most used commands first and leave out the partial name being typed")

    // \frac{num}{den}: start 0, fields at 6..<9 and 11..<14, exit 15.
    let snippet = SnippetFields(start: 0, fields: [NSRange(location: 6, length: 3), NSRange(location: 11, length: 3)], exit: 15)
    let typed = snippet.adjusted(replacing: NSRange(location: 9, length: 0), with: 2)
    try require(typed == SnippetFields(start: 0, fields: [NSRange(location: 6, length: 5), NSRange(location: 13, length: 3)], exit: 17), "Typing in a field")
    try require(snippet.adjusted(replacing: NSRange(location: 0, length: 0), with: 4) == SnippetFields(start: 4, fields: [NSRange(location: 10, length: 3), NSRange(location: 15, length: 3)], exit: 19), "Edit before")
    try require(snippet.adjusted(replacing: NSRange(location: 20, length: 2), with: 0) == snippet, "Edit after")
    try require(snippet.adjusted(replacing: NSRange(location: 8, length: 4), with: 0) == nil && snippet.adjusted(replacing: NSRange(location: 14, length: 3), with: 0) == nil, "Edits across a field or the end")
    t.pass("Tab stops follow typing in a field and edits before or after the snippet; edits across a field drop it")

    let next = snippet.move(from: NSRange(location: 6, length: 3), forward: true)
    let last = snippet.move(from: NSRange(location: 12, length: 0), forward: true)
    let back = snippet.move(from: NSRange(location: 11, length: 3), forward: false)
    try require(next?.range == NSRange(location: 11, length: 3) && next?.done == false, "Next field")
    try require(last?.range == NSRange(location: 15, length: 0) && last?.done == true && back?.range == NSRange(location: 6, length: 3), "Exit and back")
    try require(snippet.move(from: NSRange(location: 15, length: 0), forward: true) == nil && snippet.move(from: NSRange(location: 30, length: 0), forward: true) == nil, "Outside")
    t.pass("Tab selects the next field, then leaves the snippet; Shift-Tab goes back; outside the snippet Tab is unchanged")
}

/// Covers Tab in the live editor: command expansion, field navigation, nesting, the Insert menu's
/// placeholders, learned commands and the completion list.
func runSnippetUITests(_ app: AppController, _ t: TestReport) {
    guard waitUntil(60, { !app.isBuilding }), app.current?.pathExtension.lowercased() == "tex" else { t.fail("A TeX file opens"); t.finish() }
    app.auto.state = .off
    app.showEditorTab(); app.window.makeKeyAndOrderFront(nil); app.window.makeFirstResponder(app.editor)
    let editor = app.editor
    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16 = 48) {
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: app.window.windowNumber, context: nil,
                                              characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    func tab() { key("\t") }
    func type(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }
    func reset(_ text: String) {
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }
    var cursor: Int { editor.selectedRange().location }

    reset("Ratio: \\frac"); tab()
    t.check(editor.string == "Ratio: \\frac{}{}" && editor.selectedRange() == NSRange(location: 13, length: 0), "Tab after \\frac adds two empty arguments with the cursor in the first")
    type("a"); tab(); type("b")
    t.check(editor.string == "Ratio: \\frac{a}{b}" && cursor == 17, "Tab moves from the numerator to the denominator")
    tab()
    t.check(cursor == 18 && editor.snippets.isEmpty, "Tab after the last argument moves past the closing brace")
    tab()
    t.check(editor.string == "Ratio: \\frac{a}{b}    ", "Tab outside a snippet still indents")

    reset("$\\frac"); tab(); type("\\sqrt"); tab(); type("2"); tab(); tab(); type("3"); tab()
    t.check(editor.string == "$\\frac{\\sqrt{2}}{3}" && cursor == (editor.string as NSString).length, "A command expanded inside a field nests; Tab then returns to the outer snippet")

    reset("x \\\\frac"); tab()
    t.check(editor.string == "x \\\\frac    ", "A line break (\\\\) followed by text is not treated as a command")
    reset("\\once{a} \\once"); tab()
    t.check(editor.string == "\\once{a} \\once    ", "A command used only once is not expanded")
    reset("\\newcommand{\\norm}[1]{\\lVert#1\\rVert}\n$\\inner{a}{b}$, $\\inner{c}{d}$\n\\norm"); tab(); type("v"); tab(); type(" \\inner"); tab()
    t.check(editor.string.hasSuffix("\\norm{v} \\inner{}{}"), "Commands defined in the document or used repeatedly are expanded with their argument count")

    reset("Value: "); editor.undoManager?.removeAllActions()
    app.performLatexCommand("fraction")
    t.check(editor.string == "Value: \\frac{numerator}{denominator}" && editor.selectedRange() == NSRange(location: 13, length: 9), "Insert → Fraction selects the numerator placeholder")
    type("x"); tab()
    t.check(editor.selectedRange() == NSRange(location: 16, length: 11), "Tab selects the denominator placeholder")
    key("\u{19}", .shift)
    t.check(editor.selectedRange() == NSRange(location: 13, length: 1), "Shift-Tab returns to the numerator")
    tab(); type("y"); tab()
    t.check(editor.string == "Value: \\frac{x}{y}" && cursor == 18 && editor.snippets.isEmpty, "Typing replaces each placeholder and the last Tab leaves the fraction")

    reset("Start\n"); app.performLatexCommand("table")
    var stops: [String] = [(editor.string as NSString).substring(with: editor.selectedRange())]
    for _ in 0..<3 { tab(); stops.append((editor.string as NSString).substring(with: editor.selectedRange())) }
    tab()
    t.check(stops == ["Heading", "Value", "First", "1"] && cursor == (editor.string as NSString).length, "Insert → Table: Tab visits each placeholder, then ends after the table")

    reset("Note\n"); app.performLatexCommand("fraction"); editor.setSelectedRange(NSRange(location: 0, length: 0)); tab()
    t.check(editor.string.hasPrefix("    Note") && editor.snippets.isEmpty, "Tab after moving the cursor out of a snippet indents normally")
    reset("Note\n"); app.performLatexCommand("fraction"); reset("Replaced"); tab()
    t.check(editor.string == "Replaced    " && editor.snippets.isEmpty, "Replacing the text drops the snippet")

    reset("\\frac{a}{b} \\frac{c}{d} \\frametitle{T} \\fr")
    let range = editor.rangeForUserCompletion
    var index = -1
    let list = editor.completions(forPartialWordRange: range, indexOfSelectedItem: &index) ?? []
    t.check(range == NSRange(location: (editor.string as NSString).length - 3, length: 3) && list.first == "\\frac" && list.contains("\\frametitle") && index == 0, "Completion covers the backslash and offers this document's most used command first")
    editor.insertCompletion("\\frac", forPartialWordRange: range, movement: NSTextMovement.return.rawValue, isFinal: true)
    t.check(editor.string.hasSuffix(" \\frac{}{}") && cursor == (editor.string as NSString).length - 3, "Choosing a command from the list adds its arguments")
    reset("Plain wor")
    let word = editor.rangeForUserCompletion
    t.check(word == NSRange(location: 6, length: 3), "Completion for ordinary words is unchanged")

    reset("\\frac{a}{b} \\fr"); tab()
    t.check(editor.string == "\\frac{a}{b} \\fr    ", "Tab after a partial name indents as before; the completion list stays on Escape")
    t.finish()
}
