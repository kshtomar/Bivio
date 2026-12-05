import Foundation

/// Why a build failed, said the way a person would say it: what is wrong, where, and what to try.
/// The failure strip above the PDF shows it; the build log keeps the compiler's own words for
/// anyone (or any agent) who wants the detail.
struct BuildReason: Equatable {
    /// Short and specific, such as "Unknown command \mathbb" or "\begin{itemize} (line 3) is never closed".
    var title: String
    /// One sentence on what to do about it.
    var hint: String
    /// Where the compiler stopped, as it reported it (relative to the main document's folder), or "".
    var file = ""
    var line = 0
    /// Further errors after this one, at other places. TeX's later errors are often caused by the first.
    var moreErrors = 0
}

extension BuildResult {
    /// nil when the build succeeded or was stopped.
    var reason: BuildReason? {
        if success || cancelled {return nil}
        switch failure {
        case .timeout:
            return BuildReason(title:"The build ran past its time limit and was stopped",hint:"A command that calls itself, or a loop, is the usual cause. Check your latest edits.")
        case .launch:
            if log.contains("needs TeX Live") {return BuildReason(title:"TeX Live isn't installed",hint:"Install MacTeX, or choose XeLaTeX (built-in) in Settings → Compilation.")}
            return BuildReason(title:"The compiler couldn't be started",hint:"Check the compiler chosen in Settings → Compilation. Details has the system's message.")
        case .missingPDF:
            return BuildReason(title:"The compiler made no PDF",hint:"Check that the document has content between \\begin{document} and \\end{document}.")
        case .invalidPDF:
            return BuildReason(title:"The compiler made a PDF that can't be opened",hint:"Compile again. If it happens again, check the compiler chosen in Settings → Compilation.")
        default: break
        }
        if log.contains("sandbox tool") && issues.isEmpty {
            return BuildReason(title:"The compiler's sandbox isn't available on this Mac",hint:"Bivio only compiles inside a macOS sandbox. Details has the full message.")
        }
        let errors=issues.filter{$0.severity == .error}
        let located=errors.filter{$0.line>0 && !$0.file.isEmpty}
        let first=located.first ?? errors.first{!BuildReasons.isWrapperNoise($0.message)}
        var places:[String]=[]
        for issue in located where !places.contains("\(issue.file):\(issue.line)") {places.append("\(issue.file):\(issue.line)")}
        var reason=BuildReasons.reason(for:first?.message ?? "",log:log)
            ?? BuildReason(title:first.map{BuildReasons.plain($0.message)} ?? "The document couldn't be compiled",
                           hint:first == nil ? "The compiler didn't say why. Open Details to read the full log." : "Start at the line shown; the cause can be a line or two before it. Details has the full log.")
        if let first,first.line>0 {reason.file=first.file;reason.line=first.line}
        reason.moreErrors=max(0,places.count-1)
        return reason
    }
}

enum BuildReasons {
    /// Tectonic's and TeX's own words around an error, not the error itself.
    static func isWrapperNoise(_ message:String)->Bool {
        let lower=message.lowercased()
        return ["something bad happened inside","unrecoverable error","halted on potentially-recoverable error","fatal error occurred","no output pdf file produced","see the latex manual","type  h <return>","emergency stop"].contains{lower.contains($0)}
    }

    /// The compiler's message without TeX's decorations: "! LaTeX Error: File `a.tex' not found." → "File "a.tex" not found".
    static func plain(_ message:String)->String {
        var text=message.trimmingCharacters(in:.whitespaces)
        while text.hasPrefix("!") {text=String(text.dropFirst()).trimmingCharacters(in:.whitespaces)}
        for prefix in ["LaTeX Error:","LaTeX error:"] where text.hasPrefix(prefix) {text=String(text.dropFirst(prefix.count)).trimmingCharacters(in:.whitespaces)}
        text=text.replacingOccurrences(of:#"`([^`']*)'"#,with:"\"$1\"",options:.regularExpression)
        while text.hasSuffix(".") {text.removeLast()}
        text=text.trimmingCharacters(in:.whitespaces)
        if text.count>140 {text=String(text.prefix(139))+"…"}
        return text.isEmpty ? "The document couldn't be compiled" : text.prefix(1).uppercased()+text.dropFirst()
    }

    /// The reason for one compiler message. The log (when given) supplies what the message leaves
    /// out, such as which command TeX didn't know. nil: no rule fits; the caller shows the message.
    static func reason(for rawMessage:String,log:String="")->BuildReason? {
        let message=rawMessage.trimmingCharacters(in:.whitespaces).isEmpty ? "" : plain(rawMessage),lower=message.lowercased()
        func has(_ text:String)->Bool {lower.contains(text.lowercased())}
        if log.contains("no legal \\end found") && (lower.isEmpty || has("emergency stop") || has("job aborted")) {
            return BuildReason(title:"The document never reaches \\end{document}",hint:"Add \\end{document} at the end of the main file.")
        }
        if has("undefined control sequence") {
            guard let command=context(of:"Undefined control sequence",in:log).first.flatMap(trailingCommand) else {
                return BuildReason(title:"Unknown command on this line",hint:"Check the command's spelling, or load the package that defines it.")
            }
            if let package=commandPackages[String(command.dropFirst())] {
                return BuildReason(title:"Unknown command \(command)",hint:"\(command) comes from the \(package) package: add \\usepackage{\(package)} before \\begin{document}.")
            }
            return BuildReason(title:"Unknown command \(command)",hint:"Check its spelling, or load the package that defines it.")
        }
        if let name=capture(#"Environment (\S+) undefined"#,message)?.first {
            if let package=environmentPackages[name] {
                return BuildReason(title:"Unknown environment \(name)",hint:"\(name) comes from the \(package) package: add \\usepackage{\(package)} before \\begin{document}.")
            }
            if theoremNames.contains(name) {
                return BuildReason(title:"Unknown environment \(name)",hint:"Define it in the preamble first, for example \\newtheorem{\(name)}{\(name.prefix(1).uppercased()+name.dropFirst())}.")
            }
            return BuildReason(title:"Unknown environment \(name)",hint:"Check its spelling, or load the package that defines it.")
        }
        if let name=capture(#"Unable to load picture or PDF file '([^']+)'"#,message)?.first ?? capture(#"File "([^"]+\.(?:png|jpe?g|pdf|eps|gif|tiff?|bmp|svg))" not found"#,message)?.first {
            return BuildReason(title:"Can't find the image file \(name)",hint:"Check the name, extension and folder. Paths start from the main document's folder.")
        }
        if let name=capture(#"File "([^"]+)" not found"#,message)?.first ?? capture(#"can't find file "?([^"\s]+)"?"#,message)?.first {
            let base=(name as NSString).deletingPathExtension,ext=(name as NSString).pathExtension.lowercased()
            if ext == "sty" {return BuildReason(title:"The package \(base) isn't installed",hint:"Check the spelling in \\usepackage{\(base)}. If it's right, install the package from the Packages view.")}
            if ext == "cls" {return BuildReason(title:"The document class \(base) isn't installed",hint:"Check the spelling in \\documentclass{\(base)}. If it's right, install the class from the Packages view.")}
            return BuildReason(title:"Can't find the file \(name)",hint:"Check the name and folder. Paths start from the main document's folder.")
        }
        if has("missing $ inserted") {
            let at=context(of:"Missing $ inserted",in:log).last{$0.hasPrefix("l.")}?.trimmingCharacters(in:.whitespaces) ?? ""
            if at.hasSuffix("_") {return BuildReason(title:"Underscore _ outside math mode",hint:"Write \\_ for an underscore in text, or put the formula between $ and $.")}
            if at.hasSuffix("^") {return BuildReason(title:"Caret ^ outside math mode",hint:"Write \\^{} for a caret in text, or put the formula between $ and $.")}
            return BuildReason(title:"Math used outside math mode",hint:"Put formulas between $ and $, and write \\_ or \\^{} for those characters in text. The cause can be on an earlier line.")
        }
        if let command=capture(#"File ended while scanning use of (\\[A-Za-z@]+)"#,message)?.first {
            return BuildReason(title:command.contains("@") ? "A { is never closed" : "\(command){…} is never closed",hint:"A { has no matching }: the file ended first. Look from \(command.contains("@") ? "your latest edit" : command) to the end of the file.")
        }
        if let command=capture(#"Paragraph ended before (\\[A-Za-z@]+) was complete"#,message)?.first {
            return BuildReason(title:command.contains("@") ? "A { is never closed" : "\(command){…} is never closed",hint:"A blank line came before its }. Add the }, or remove the blank line.")
        }
        if has("runaway argument") {return BuildReason(title:"A { is never closed",hint:"A { has no matching }. Look between your latest edit and the line shown.")}
        if let parts=capture(#"\\begin\{([^}]+)\} on input line (\d+) ended by \\end\{([^}]+)\}"#,message) {
            if parts[2] == "document" {return BuildReason(title:"\\begin{\(parts[0])} (line \(parts[1])) is never closed",hint:"Add \\end{\(parts[0])} where it should end.")}
            return BuildReason(title:"\\begin{\(parts[0])} (line \(parts[1])) is closed by \\end{\(parts[2])}",hint:"Make the two match, or add the missing \\end{\(parts[0])} before \\end{\(parts[2])}.")
        }
        if let parts=capture(#"\\begin\{([^}]+)\} ended by \\end\{([^}]+)\}"#,message) {
            return BuildReason(title:"\\end{\(parts[1])} has no \\begin{\(parts[1])}",hint:"Remove it, or add \\begin{\(parts[1])} where it should start.")
        }
        if has("too many }'s") {return BuildReason(title:"There's an extra }",hint:"Remove it, or add the { it should close.")}
        if has("extra }, or forgotten $") {return BuildReason(title:"An extra } or a missing $",hint:"Check the braces and $ signs of the formula on this line.")}
        if let command=capture(#"Argument of (\\[A-Za-z@]+) has an extra \}"#,message)?.first {return BuildReason(title:"\(command)'s argument has an extra }",hint:"Check the braces in \(command){…}.")}
        if has("missing } inserted") {return BuildReason(title:"A } is missing",hint:"Close the group or formula that starts before this point.")}
        if has("missing { inserted") {return BuildReason(title:"A { is missing",hint:"^, _ and commands such as \\frac need their argument in braces: x^{10}, \\frac{a}{b}.")}
        if has("missing \\begin{document}") {return BuildReason(title:"Text before \\begin{document}",hint:"Move it after \\begin{document}, or check the preamble for a typo.")}
        if has("perhaps a missing \\item") {return BuildReason(title:"A list entry is missing \\item",hint:"Start every entry of itemize, enumerate or description with \\item.")}
        if has("lonely \\item") {return BuildReason(title:"\\item outside a list",hint:"Put it inside \\begin{itemize} … \\end{itemize}, or enumerate.")}
        if has("extra alignment tab") {return BuildReason(title:"A table row has too many columns",hint:"Remove an &, or add a column to the table's column list, such as {lll}.")}
        if has("misplaced alignment tab character") {return BuildReason(title:"An & outside a table",hint:"Write \\& for an ampersand in text.")}
        if has("there's no line here to end") {return BuildReason(title:"A \\\\ with no line to end",hint:"Remove the \\\\. Leave an empty line to start a new paragraph.")}
        if has("double superscript") {return BuildReason(title:"Two ^ in a row",hint:"Group them: write x^{ab} or {x^a}^b.")}
        if has("double subscript") {return BuildReason(title:"Two _ in a row",hint:"Group them: write x_{ab} or {x_a}_b.")}
        if has("can be used only in preamble") {
            let command=context(of:"Can be used only in preamble",in:log).last{$0.hasPrefix("l.")}.flatMap(trailingCommand)
            return BuildReason(title:"\(command ?? "This command") only works before \\begin{document}",hint:"Move it into the preamble, above \\begin{document}.")
        }
        if let command=capture(#"Command (\\[A-Za-z@]+) already defined"#,message)?.first {return BuildReason(title:"\(command) is already defined",hint:"Pick another name, or use \\renewcommand to replace it.")}
        if has("illegal unit of measure") {return BuildReason(title:"A length is missing its unit",hint:"Add a unit such as pt, mm, cm, in or em, for example \\vspace{2cm}.")}
        if has("missing number, treated as zero") {return BuildReason(title:"A number is missing",hint:"A command expected a number or a length here, such as 3 or 2cm.")}
        if let package=capture(#"Option clash for package (\S+)"#,message)?.first {return BuildReason(title:"\(package) is loaded twice with different options",hint:"Load it once, with all its options together.")}
        if let parts=capture(#"Unknown option "([^"]+)" for package "([^"]+)""#,message) {return BuildReason(title:"\(parts[1]) has no option \(parts[0])",hint:"Check the option's spelling in the package's documentation.")}
        if has("missing \\right. inserted") {return BuildReason(title:"\\left without \\right",hint:"Every \\left( needs a matching \\right) in the same formula.")}
        if has("extra \\right") {return BuildReason(title:"\\right without \\left",hint:"Every \\right) needs a matching \\left( in the same formula.")}
        if has("display math should end with $$") {return BuildReason(title:"A displayed formula isn't closed",hint:"Close \\[ with \\] (or $$ with $$) before the paragraph ends.")}
        if has("bad math environment delimiter") {return BuildReason(title:"A formula starts inside another",hint:"Remove the extra $, \\( or \\[ inside the formula.")}
        if let character=capture(#"Unicode character (.+?) \(U\+"#,message)?.first ?? (has("not set up for use with latex") ? "" : nil) {
            return BuildReason(title:character.isEmpty ? "The compiler can't typeset a character" : "The compiler can't typeset the character \(character)",hint:"Choose XeLaTeX (built-in) or LuaLaTeX in Settings → Compilation, or write the character as a LaTeX command.")
        }
        if has("tex capacity exceeded") {return BuildReason(title:"TeX ran out of memory",hint:"Usually a command that calls itself. Check your latest \\newcommand definitions.")}
        if has("dimension too large") {return BuildReason(title:"A size is too large",hint:"Check lengths and image sizes; TeX allows at most about 5.7 metres.")}
        if has("not in outer par mode") {return BuildReason(title:"A figure or table is inside something that can't hold it",hint:"Move the figure, table or margin note out of boxes, tables and other floats.")}
        if has("too many unprocessed floats") {return BuildReason(title:"Too many figures and tables waiting for a place",hint:"Add \\clearpage after a few of them, or allow more placements with [htbp].")}
        if has("macro parameter character #") {return BuildReason(title:"A # in text",hint:"Write \\# for a hash sign.")}
        if has("illegal parameter number in definition") {return BuildReason(title:"A # in a definition has no argument",hint:"Use #1, #2 … only up to the number of arguments the command takes.")}
        if has("illegal character in array arg") {return BuildReason(title:"The table's column list has a letter it doesn't know",hint:"Use l, c, r or p{width}, or load the package that defines the other column types.")}
        if let name=capture(#"Undefined color "([^"]+)""#,message)?.first {return BuildReason(title:"Unknown color \(name)",hint:"Check its spelling, or define it with \\definecolor.")}
        if let name=capture(#"No counter "([^"]+)" defined"#,message)?.first {return BuildReason(title:"Unknown counter \(name)",hint:"Check its spelling, or create it with \\newcounter{\(name)}.")}
        if let font=capture(#"The font "([^"]+)" cannot be found"#,message)?.first {return BuildReason(title:"The font \(font) isn't installed",hint:"Install it with Font Book, or choose a font that is.")}
        if let command=capture(#"Use of (\\[A-Za-z@]+) doesn't match its definition"#,message)?.first {return BuildReason(title:"\(command) is written the wrong way",hint:"Check how its arguments are written against its definition or documentation.")}
        if has("\\verb illegal in argument") || has("\\verb invalid in argument") {return BuildReason(title:"\\verb inside another command",hint:"\\verb can't be inside another command's argument. Use \\texttt instead.")}
        if let parts=capture(#"^Package (\S+) Error: (.+)$"#,message) {return BuildReason(title:"\(parts[0]): \(plain(parts[1]))",hint:"The \(parts[0]) package reported this. Its documentation explains the message.")}
        return nil
    }

    /// The lines TeX printed after an error, up to the line of source it stopped on ("l.12 …").
    /// Only TeX's own report counts (a "!" line or a TeX Live "file:line:" line), not Tectonic's summary.
    static func context(of phrase:String,in log:String)->[String] {
        let lines=log.components(separatedBy:.newlines)
        let fileLine=try! NSRegularExpression(pattern:#"^[^\s:]+:\d+: "#)
        guard let start=lines.firstIndex(where:{line in
            let trimmed=line.trimmingCharacters(in:.whitespaces)
            guard trimmed.localizedCaseInsensitiveContains(phrase),!trimmed.hasPrefix("error:"),!trimmed.hasPrefix("warning:") else{return false}
            return trimmed.hasPrefix("!") || fileLine.firstMatch(in:trimmed,range:NSRange(location:0,length:(trimmed as NSString).length)) != nil
        }) else{return []}
        var context:[String]=[]
        for line in lines[(start+1)...].prefix(14) {
            let trimmed=line.trimmingCharacters(in:.whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("See the LaTeX manual") || trimmed.hasPrefix("Type  H <return>") || trimmed == "..." {continue}
            context.append(line)
            if trimmed.range(of:#"^l\.\d+"#,options:.regularExpression) != nil {break}
        }
        return context
    }

    /// The command a line of TeX context ends with: "l.3 Hello \foo" → "\foo".
    static func trailingCommand(_ line:String)->String? {
        capture(#"(\\[A-Za-z@]+)\s*$"#,line)?.first
    }

    static func capture(_ pattern:String,_ text:String)->[String]? {
        guard let expression=try? NSRegularExpression(pattern:pattern,options:[.caseInsensitive]),
              let match=expression.firstMatch(in:text,range:NSRange(location:0,length:(text as NSString).length)) else{return nil}
        return (1..<match.numberOfRanges).map{match.range(at:$0).location == NSNotFound ? "" : (text as NSString).substring(with:match.range(at:$0))}
    }

    /// Commands people use without loading their package, and the package that defines them.
    static let commandPackages:[String:String]=[
        "mathbb":"amssymb","mathfrak":"amssymb","checkmark":"amssymb","blacksquare":"amssymb","therefore":"amssymb","because":"amssymb","varnothing":"amssymb","lesssim":"amssymb","gtrsim":"amssymb",
        "text":"amsmath","eqref":"amsmath","dfrac":"amsmath","tfrac":"amsmath","binom":"amsmath","operatorname":"amsmath","DeclareMathOperator":"amsmath","boldsymbol":"amsmath","overset":"amsmath","underset":"amsmath","xrightarrow":"amsmath","intertext":"amsmath",
        "mathscr":"mathrsfs","bm":"bm","coloneqq":"mathtools","mathclap":"mathtools","mathds":"dsfont","llbracket":"stmaryrd","rrbracket":"stmaryrd",
        "includegraphics":"graphicx","rotatebox":"graphicx","scalebox":"graphicx","resizebox":"graphicx",
        "url":"url","href":"hyperref","hypersetup":"hyperref","autoref":"hyperref","nameref":"hyperref","phantomsection":"hyperref","texorpdfstring":"hyperref",
        "textcolor":"xcolor","color":"xcolor","definecolor":"xcolor","colorbox":"xcolor","rowcolor":"colortbl","cellcolor":"colortbl",
        "toprule":"booktabs","midrule":"booktabs","bottomrule":"booktabs","cmidrule":"booktabs",
        "SI":"siunitx","si":"siunitx","num":"siunitx","qty":"siunitx","unit":"siunitx","ang":"siunitx",
        "citep":"natbib","citet":"natbib","citeauthor":"natbib",
        "addbibresource":"biblatex","printbibliography":"biblatex","textcite":"biblatex","parencite":"biblatex","autocite":"biblatex",
        "lipsum":"lipsum","blindtext":"blindtext","multirow":"multirow","makecell":"makecell","newcolumntype":"array",
        "hl":"soul","sout":"ulem","uline":"ulem","enquote":"csquotes","cref":"cleveref","Cref":"cleveref",
        "theoremstyle":"amsthm","qedhere":"amsthm",
        "lstinline":"listings","lstset":"listings","lstinputlisting":"listings",
        "tikz":"tikz","usetikzlibrary":"tikz","pgfplotsset":"pgfplots",
        "captionof":"caption","captionsetup":"caption","subfloat":"subfig","FloatBarrier":"placeins",
        "setmainfont":"fontspec","setsansfont":"fontspec","setmonofont":"fontspec","fontspec":"fontspec",
        "geometry":"geometry","newgeometry":"geometry","doublespacing":"setspace","onehalfspacing":"setspace","singlespacing":"setspace","setstretch":"setspace",
        "xspace":"xspace","ce":"mhchem","nicefrac":"nicefrac","sfrac":"xfrac","cancel":"cancel",
        "fancyhf":"fancyhdr","fancyhead":"fancyhdr","fancyfoot":"fancyhdr","titleformat":"titlesec","titlespacing":"titlesec","setlist":"enumitem","newlist":"enumitem",
        "todo":"todonotes","missingfigure":"todonotes","listoftodos":"todonotes","degree":"gensymb","celsius":"gensymb","euro":"eurosym","ding":"pifont",
        "tcbset":"tcolorbox","newtcolorbox":"tcolorbox","includepdf":"pdfpages","verbatiminput":"verbatim","AtBeginEnvironment":"etoolbox",
        "gls":"glossaries","newglossaryentry":"glossaries","makeglossaries":"glossaries","printglossaries":"glossaries","printindex":"makeidx",
    ]
    /// Environments that need a package, and the package.
    static let environmentPackages:[String:String]=[
        "align":"amsmath","align*":"amsmath","aligned":"amsmath","alignat":"amsmath","alignat*":"amsmath","gather":"amsmath","gather*":"amsmath","multline":"amsmath","multline*":"amsmath","split":"amsmath","equation*":"amsmath",
        "matrix":"amsmath","pmatrix":"amsmath","bmatrix":"amsmath","Bmatrix":"amsmath","vmatrix":"amsmath","Vmatrix":"amsmath","smallmatrix":"amsmath","cases":"amsmath","subequations":"amsmath","dcases":"mathtools",
        "proof":"amsthm","tikzpicture":"tikz","axis":"pgfplots","circuitikz":"circuitikz","lstlisting":"listings","Verbatim":"fancyvrb",
        "longtable":"longtable","tabularx":"tabularx","tabulary":"tabulary","tblr":"tabularray","threeparttable":"threeparttable",
        "subfigure":"subcaption","multicols":"multicol","wrapfigure":"wrapfig","algorithm":"algorithm","algorithmic":"algpseudocode",
        "tcolorbox":"tcolorbox","mdframed":"mdframed","framed":"framed","spacing":"setspace","comment":"comment","landscape":"pdflscape","adjustbox":"adjustbox","appendices":"appendix","forest":"forest",
    ]
    /// Environments a document defines itself with \newtheorem.
    static let theoremNames:Set<String>=["theorem","lemma","definition","corollary","proposition","remark","example","conjecture","claim","exercise","problem","notation","assumption","observation"]
}
