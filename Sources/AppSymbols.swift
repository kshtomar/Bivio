import AppKit

extension AppController {
    var symbolsShown:Bool {symbolsBrowser?.view.isHidden == false}
    @objc func showSymbolsTab() {
        guard !symbolsShown else{return}
        guard let library=symbolLibrary else{alert("Symbol library unavailable","Rebuild LaTeX Workbench to include its local symbol library.");return}
        if symbolsBrowser == nil {
            let browser=SymbolsBrowserController(app:self,library:library);symbolsBrowser=browser
            let view=browser.view!,area=splitController.view
            window.contentView!.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:area.leadingAnchor),view.trailingAnchor.constraint(equalTo:area.trailingAnchor),view.topAnchor.constraint(equalTo:area.topAnchor),view.bottomAnchor.constraint(equalTo:area.bottomAnchor)])
        }
        packageBrowser?.view.isHidden=true
        symbolsBrowser?.captureInsertionPoint();symbolsBrowser?.view.isHidden=false;symbolsBrowser?.focus();updateActivityTabs()
    }
    func hideSymbolsBrowser(){symbolsBrowser?.view.isHidden=true;updateActivityTabs()}
    func insertLibrarySymbol(_ symbol:LibrarySymbol,anchor:SymbolInsertionAnchor,format:Int=0)throws {
        guard session == anchor.session,current?.path == anchor.file.path,revision == anchor.revision,
              current?.pathExtension.lowercased() == "tex",NSMaxRange(anchor.range)<=(editor.string as NSString).length else{
            throw AgentError("DOCUMENT_CHANGED","The source changed. Return to Editor, choose the insertion point, then open Symbols again.")
        }
        let text=editor.string as NSString,prefix=text.substring(to:anchor.range.location)
        let math=Self.symbolMathContext(prefix)
        let snippet:String
        if format == 1 {snippet=symbol.command}
        else if format == 2 {snippet=symbol.math ? "\\(\(symbol.command)\\)" : "\\(\\mbox{\(symbol.command)}\\)"}
        else if symbol.math && !symbol.text && !math {snippet="\\(\(symbol.command)\\)"}
        else if symbol.text && !symbol.math && math {snippet="\\mbox{\(symbol.command)}"}
        else {snippet=symbol.command}
        var insertion=snippet
        let after=NSMaxRange(anchor.range)
        if let last=insertion.unicodeScalars.last,CharacterSet.letters.contains(last),after<text.length,
           let next=UnicodeScalar(text.character(at:after)),CharacterSet.letters.contains(next) {insertion += " "}
        window.makeFirstResponder(editor)
        editor.insertText(insertion,replacementRange:anchor.range);editor.scrollRangeToVisible(editor.selectedRange())
    }
    /// Detect the usual LaTeX math delimiters/environments for automatic insertion. Explicit
    /// Command only / Inline math modes remain available for custom macros and verbatim text.
    static func symbolMathContext(_ prefix:String)->Bool {
        let chars=Array(prefix);var i=0,dollar=0,bracket=false,environment=0
        let mathEnvironments:Set<String>=["math","displaymath","equation","equation*","align","align*","alignat","alignat*","gather","gather*","multline","multline*","eqnarray","eqnarray*","flalign","flalign*"]
        while i<chars.count {
            if chars[i] == "%" {while i<chars.count && chars[i] != "\n" {i += 1};continue}
            if chars[i] == "\\",i+1<chars.count {
                let next=chars[i+1]
                if next == "(" || next == "[" {bracket=true;i += 2;continue}
                if next == ")" || next == "]" {bracket=false;i += 2;continue}
                if next == "\\" || next == "$" || next == "%" {i += 2;continue}
                var j=i+1;while j<chars.count && chars[j].isLetter {j += 1}
                let command=String(chars[(i+1)..<j])
                if (command == "begin" || command == "end"),j<chars.count,chars[j] == "{" {
                    let start=j+1;j += 1;while j<chars.count && chars[j] != "}" {j += 1}
                    if j<chars.count,mathEnvironments.contains(String(chars[start..<j])) {environment=max(0,environment+(command == "begin" ? 1 : -1))}
                }
                i=max(i+1,j);continue
            }
            if chars[i] == "$" {
                let count=i+1<chars.count && chars[i+1] == "$" ? 2 : 1
                dollar=dollar == count ? 0 : count;i += count;continue
            }
            i += 1
        }
        return dollar != 0 || bracket || environment>0
    }
}
