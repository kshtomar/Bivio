import AppKit

func runSpellingTests(_ app:AppController,_ t:TestReport) {
    func checked(_ source:String,_ word:String)->Bool {
        let range=(source as NSString).range(of:word)
        return LatexSpelling.allows(range,excluded:LatexSpelling.exclusions(in:source),length:(source as NSString).length)
    }
    let prose=#"\section{Mispelled heading} Ordinary sentnce with \textbf{emphaticc prose} and \href{https://badspeling.test}{readabble words}."#
    t.check(["Mispelled","sentnce","emphaticc","readabble"].allSatisfy{checked(prose,$0)},"Headings, formatted prose and hyperlink display text remain checkable")
    t.check(!checked(prose,"section") && !checked(prose,"badspeling"),"Commands and hyperlink destinations are excluded")
    let structural=#"\usepackage[badoption]{badpackage} \cite[see][p. 3]{badkey} \label{badlabel} \includegraphics[width=5cm]{bad/path.png} \input{badfile} \textcolor{badcolor}{colourr prose}"#
    t.check(["badoption","badpackage","badkey","badlabel","bad/path.png","badfile","badcolor"].allSatisfy{!checked(structural,$0)} && checked(structural,"colourr"),"Package options, citation keys, labels, paths and colors are excluded while colored prose is checked")
    for math in [#"$badmath$"#,#"$$badmath$$"#,#"\(badmath\)"#,#"\[badmath\]"#,#"\begin{align*}badmath\end{align*}"#] {
        t.check(!checked(math+" afterr","badmath") && checked(math+" afterr","afterr"),"Math context is excluded and following prose resumes: \(math)")
    }
    let comments="beforee % hiddenn $ \\begin{align}\nnextt \\% visiblee \\$ visibletoo"
    t.check(!checked(comments,"hiddenn") && ["beforee","nextt","visiblee","visibletoo"].allSatisfy{checked(comments,$0)},"Comments and escaped percent/dollar signs do not corrupt prose context")
    let mathComment="\\begin{align} x % \\end{align}\nmathword \\end {align} afterr"
    t.check(!checked(mathComment,"mathword") && checked(mathComment,"afterr"),"Commented math endings are ignored and whitespace before environment arguments is accepted")
    let table=#"\begin{tabular}[t]{badcolumns} cellword \end{tabular} \fcolorbox{badframe}{badbackground}{boxword}"#
    t.check(["badcolumns","badframe","badbackground"].allSatisfy{!checked(table,$0)} && checked(table,"cellword") && checked(table,"boxword"),"Table column specifications and frame colors are skipped while cell and box prose is checked")
    for env in ["verbatim","lstlisting","minted","comment"] {
        let source="\\begin{\(env)}badcode \\foo $ %\n\\end{\(env)} afterr"
        t.check(!checked(source,"badcode") && checked(source,"afterr"),"\(env) bodies are excluded")
    }
    let inline=#"\verb|badcode| \verb*+badverb+ \lstinline[language=Python]!badlisting! afterr"#
    t.check(["badcode","badverb","badlisting"].allSatisfy{!checked(inline,$0)} && checked(inline,"afterr"),"Inline verbatim and listing delimiters are respected")
    let definitions=#"\newcommand{\badmacro}[1]{badbody {nestedbody}} \def\other#1{otherbody} afterr"#
    t.check(["badmacro","badbody","nestedbody","otherbody"].allSatisfy{!checked(definitions,$0)} && checked(definitions,"afterr"),"Macro definitions are skipped with balanced nested arguments")
    for unfinished in [#"$unfinished"#,#"\(unfinished"#,#"\cite{unfinished"#,#"\begin{verbatim}unfinished"#] {
        t.check(!checked(unfinished,"unfinished"),"Incomplete syntax remains excluded while typing: \(unfinished)")
    }
    let unicode="😀 café \\ref{clé} naïve sentnce"
    t.check(!checked(unicode,"clé") && checked(unicode,"naïve") && checked(unicode,"sentnce"),"UTF-16 offsets preserve Unicode prose after emoji and accented identifiers")
    let links="Visitt https://badspeling.example/path and badname@example.test afterwards"
    t.check(!checked(links,"badspeling") && !checked(links,"badname") && checked(links,"Visitt"),"Bare URLs and email addresses are excluded")
    t.check(!LatexSpelling.allows(NSRange(location:NSNotFound,length:1),excluded:IndexSet(),length:5) && !LatexSpelling.allows(NSRange(location:4,length:2),excluded:IndexSet(),length:5),"Invalid or stale checking ranges are rejected")

    guard waitUntil(60,{!app.isBuilding}) else{t.fail("Fixture build finishes");t.finish()}
    app.auto.state = .off
    let source=#"A mispelled sentnce. \badcommand{readabble prose} $mathmistakke$ \cite{citationmistakke}"#
    app.setEditor(source)
    let editor=app.editor,all=NSRange(location:0,length:(source as NSString).length)
    let selection=NSRange(location:2,length:0);editor.setSelectedRange(selection)
    let revision=app.revision,dirty=app.dirty
    editor.checkText(in:all,types:NSTextCheckingResult.CheckingType.spelling.rawValue,options:[.orthography:NSOrthography.defaultOrthography(forLanguage:"en_US")])
    func spelling(_ word:String)->Int {
        let range=(editor.string as NSString).range(of:word)
        return (editor.layoutManager?.temporaryAttribute(.spellingState,atCharacterIndex:range.location,effectiveRange:nil) as? NSNumber)?.intValue ?? 0
    }
    // AppKit deliberately suppresses the word currently being edited (mispelled).
    t.check(waitUntil(15,{spelling("sentnce") != 0}),"Native spell checker underlines misspelled prose away from the caret")
    t.check(spelling("badcommand") == 0 && spelling("mathmistakke") == 0 && spelling("citationmistakke") == 0,"Native checking leaves commands, math and citation keys unmarked")
    t.check(editor.string == source && editor.selectedRange() == selection && app.revision == revision && app.dirty == dirty && !editor.isAutomaticSpellingCorrectionEnabled,"Checking never rewrites source, selection, undo revision or dirty state; autocorrection stays off")
    // Simulate a context-changing edit without touching any human project.
    editor.insertText("$",replacementRange:NSRange(location:0,length:0))
    t.check(waitUntil(15,{spelling("sentnce") == 0}),"Adding a math delimiter automatically clears stale prose underlines")
    editor.insertText("",replacementRange:NSRange(location:0,length:1))
    t.check(waitUntil(15,{spelling("sentnce") != 0}),"Removing the delimiter automatically restores prose checking")
    t.check(editor.undoManager?.canUndo == true,"Spell checking preserves editing Undo")
    capture(app.window,"latex-spelling",t)
    t.finish()
}
