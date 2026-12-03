import AppKit

/// A lexical filter, not a TeX interpreter. Offsets stay in the editor's UTF-16 coordinate space.
/// Unknown commands are skipped, but their arguments remain prose unless known to be structural.
struct LatexSpelling {
    static func exclusions(in source:String)->IndexSet {
        let text=source as NSString,chars=Array(source.utf16),count=chars.count
        var excluded=IndexSet(),i=0
        func hide(_ start:Int,_ end:Int) {if end>start {excluded.insert(integersIn:start..<min(end,count))}}
        func letter(_ c:UInt16)->Bool {(65...90).contains(c) || (97...122).contains(c) || c == 64}
        func space(_ c:UInt16)->Bool {c == 32 || c == 9 || c == 10 || c == 13}
        func whitespace(_ p:Int)->Int {var q=p;while q<count && space(chars[q]) {q += 1};return q}
        // Balanced groups handle nested paths/options, escaped delimiters and comments. An
        // unfinished structural group stays excluded while the user is still typing it.
        func group(_ start:Int,_ opening:UInt16,_ closing:UInt16)->Int {
            var q=start+1,depth=1
            while q<count {
                if chars[q] == 92 {q=min(count,q+2);continue}
                if chars[q] == 37 {while q<count && chars[q] != 10 {q += 1};continue}
                if chars[q] == opening {depth += 1}
                if chars[q] == closing {depth -= 1;if depth == 0 {return q+1}}
                q += 1
            }
            return count
        }
        let opaque:Set<String>=["documentclass","usepackage","RequirePackage","PassOptionsToPackage","PassOptionsToClass",
            "label","ref","pageref","eqref","autoref","cref","Cref","vref","nameref","cite","citep","citet","citeauthor","citeyear","parencite","textcite","autocite","nocite",
            "bibliography","bibliographystyle","addbibresource","input","include","includeonly","includegraphics","graphicspath","url","path","href",
            "hspace","vspace","setlength","addtolength","setcounter","addtocounter","newcounter","newlength","geometry","hypersetup","lstset",
            "color","textcolor","colorbox","fcolorbox","definecolor","fontfamily","fontencoding","fontsize","rule","ensuremath","num","SI","si","qty","newtheorem",
            "newcommand","renewcommand","providecommand","DeclareRobustCommand","newenvironment","renewenvironment","def","gdef","edef","xdef"]
        let definitions:Set<String>=["newcommand","renewcommand","providecommand","DeclareRobustCommand","newenvironment","renewenvironment","def","gdef","edef","xdef"]
        let argumentCounts:[String:Int] = ["PassOptionsToPackage":2,"PassOptionsToClass":2,"setlength":2,"addtolength":2,"setcounter":2,"addtocounter":2,"definecolor":3,"fontsize":2,"rule":2,"fcolorbox":2,"SI":2,"qty":2,"newcommand":2,"renewcommand":2,"providecommand":2,"DeclareRobustCommand":2,"newenvironment":3,"renewenvironment":3]
        let ignoredEnvironments:Set<String>=["math","displaymath","equation","equation*","align","align*","alignat","alignat*","aligned","alignedat","gather","gather*","gathered","multline","multline*","eqnarray","eqnarray*","flalign","flalign*","split","array","matrix","pmatrix","bmatrix","Bmatrix","vmatrix","Vmatrix","smallmatrix","cases","verbatim","verbatim*","Verbatim","BVerbatim","LVerbatim","lstlisting","minted","comment","filecontents","filecontents*"]
        let literalEnvironments:Set<String>=["verbatim","verbatim*","Verbatim","BVerbatim","LVerbatim","lstlisting","minted","comment","filecontents","filecontents*"]
        func environmentEnd(_ name:String,_ start:Int)->Int {
            if literalEnvironments.contains(name) {
                let ending=text.range(of:"\\end{\(name)}",range:NSRange(location:start,length:count-start))
                return ending.location == NSNotFound ? count : NSMaxRange(ending)
            }
            var q=start,depth=1
            while q<count {
                if chars[q] == 37 {while q<count && chars[q] != 10 {q += 1};continue}
                guard chars[q] == 92 else{q += 1;continue}
                let commandStart=q+1;var end=commandStart
                while end<count && letter(chars[end]) {end += 1}
                let command=text.substring(with:NSRange(location:commandStart,length:end-commandStart))
                let argument=whitespace(end)
                if (command == "begin" || command == "end"),argument<count,chars[argument] == 123 {
                    let after=group(argument,123,125)
                    let environment=text.substring(with:NSRange(location:argument+1,length:max(0,after-argument-2)))
                    if environment == name {depth += command == "begin" ? 1 : -1;if depth == 0 {return after}}
                    q=after
                } else {q=max(q+2,end)}
            }
            return count
        }
        while i<count {
            let start=i
            if chars[i] == 37 {
                while i<count && chars[i] != 10 {i += 1};hide(start,i);continue
            }
            if chars[i] == 36 {
                let width=i+1<count && chars[i+1] == 36 ? 2 : 1;i += width
                while i<count {
                    if chars[i] == 92 {i=min(count,i+2);continue}
                    if chars[i] == 37 {while i<count && chars[i] != 10 {i += 1};continue}
                    if chars[i] == 36 && (width == 1 || (i+1<count && chars[i+1] == 36)) {i += width;break}
                    i += 1
                }
                hide(start,i);continue
            }
            if chars[i] == 92 {
                i += 1;guard i<count else{hide(start,i);break}
                if chars[i] == 40 || chars[i] == 91 {
                    let closing:UInt16=chars[i] == 40 ? 41 : 93;i += 1
                    while i<count {
                        if chars[i] == 37 {while i<count && chars[i] != 10 {i += 1};continue}
                        if chars[i] == 92,i+1<count {
                            if chars[i+1] == closing {i += 2;break}
                            i += 2
                        } else {i += 1}
                    }
                    hide(start,i);continue
                }
                if !letter(chars[i]) {i += 1;hide(start,i);continue}
                let nameStart=i;while i<count && letter(chars[i]) {i += 1}
                let name=text.substring(with:NSRange(location:nameStart,length:i-nameStart))
                if i<count && chars[i] == 42 {i += 1}
                hide(start,i)
                if name == "verb" || name == "lstinline" {
                    if i<count && chars[i] == 91 {i=group(i,91,93)}
                    if i<count && !space(chars[i]) {
                        let delimiter=chars[i];i += 1
                        while i<count && chars[i] != delimiter && chars[i] != 10 {i += 1}
                        if i<count && chars[i] == delimiter {i += 1}
                    }
                    hide(start,i);continue
                }
                // Optional arguments usually contain keys, dimensions or identifiers.
                var q=whitespace(i)
                while q<count && chars[q] == 91 {let end=group(q,91,93);hide(q,end);i=end;q=whitespace(i)}
                if name == "begin" || name == "end" {
                    if q<count && chars[q] == 123 {
                        let end=group(q,123,125)
                        let environment=text.substring(with:NSRange(location:q+1,length:max(0,end-q-2)))
                        hide(q,end);i=end
                        if name == "begin" && ignoredEnvironments.contains(environment) {
                            i=environmentEnd(environment,i);hide(start,i)
                        } else if name == "begin" {
                            var next=whitespace(i)
                            while next<count && chars[next] == 91 {let end=group(next,91,93);hide(next,end);i=end;next=whitespace(i)}
                            let count=["tabular":1,"tabular*":2,"tabularx":2,"minipage":1,"thebibliography":1][environment] ?? 0
                            for _ in 0..<count {
                                guard next<chars.count && chars[next] == 123 else{break}
                                let end=group(next,123,125);hide(next,end);i=end;next=whitespace(i)
                            }
                        }
                    }
                    continue
                }
                if opaque.contains(name) {
                    if definitions.contains(name) {
                        // Definitions may include an unbraced control sequence and parameters.
                        while q<count && chars[q] != 123 && chars[q] != 10 {q += 1}
                    }
                    var arguments=0
                    while q<count && chars[q] == 123 {
                        let end=group(q,123,125);hide(q,end);i=end;arguments += 1;q=whitespace(i)
                        while q<count && chars[q] == 91 {let end=group(q,91,93);hide(q,end);i=end;q=whitespace(i)}
                        if arguments >= (argumentCounts[name] ?? 1) {break}
                    }
                    if definitions.contains(name) {hide(start,i)}
                }
                continue
            }
            if chars[i] == 123 || chars[i] == 125 {hide(i,i+1)}
            i += 1
        }
        // Also protect pasted, unwrapped URLs and email addresses.
        if let regex=try? NSRegularExpression(pattern:#"(?:https?://|www\.)[^\s{}]+|[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}"#) {
            for match in regex.matches(in:source,range:NSRange(location:0,length:count)) {hide(match.range.location,NSMaxRange(match.range))}
        }
        return excluded
    }

    static func allows(_ range:NSRange,excluded:IndexSet,length:Int)->Bool {
        guard range.location != NSNotFound,range.length>0,range.location<=length,range.length<=length-range.location else{return false}
        return !excluded.intersects(integersIn:range.location..<NSMaxRange(range))
    }
}

extension AppController {
    func textView(_ textView:NSTextView,shouldSetSpellingState value:Int,range:NSRange)->Int {
        guard textView === editor else{return value}
        return editor.permitsSpelling(in:range) ? value : 0
    }
    func textView(_ view:NSTextView,didCheckTextIn range:NSRange,types checkingTypes:NSTextCheckingTypes,
                  options:[NSSpellChecker.OptionKey:Any],results:[NSTextCheckingResult],orthography:NSOrthography,wordCount:Int)->[NSTextCheckingResult] {
        guard view === editor else{return results}
        return results.filter {$0.resultType == .spelling && editor.permitsSpelling(in:$0.range)}
    }
}
