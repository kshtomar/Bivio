import Foundation

enum BuildSeverity:String {case error,warning}
enum BuildFailure:String {case compiler,timeout,launch,missingPDF,invalidPDF}

/// Keep unknown diagnostics verbatim. Never invent a source location for an unlocated error.
func parseBuildDiagnostics(_ log:String)->[BuildIssue] {
    let located=try! NSRegularExpression(pattern:#"^(?:(error|warning):\s*)?(.+?):(\d+):\s*(.+)$"#,options:.caseInsensitive)
    let global=try! NSRegularExpression(pattern:#"^(error:|warning:|!\s*|LaTeX(?: Font)? Warning:|Package .+? Warning:)\s*(.+)$"#,options:.caseInsensitive)
    var issues:[BuildIssue]=[]
    for raw in log.components(separatedBy:.newlines) {
        let line=raw.trimmingCharacters(in:.whitespaces),ns=line as NSString,range=NSRange(location:0,length:ns.length)
        let issue:BuildIssue
        if let m=located.firstMatch(in:line,range:range),let number=Int(ns.substring(with:m.range(at:3))),number>0 {
            let prefix=m.range(at:1).location == NSNotFound ? "" : ns.substring(with:m.range(at:1)).lowercased()
            let message=ns.substring(with:m.range(at:4))
            let warning=prefix == "warning" || message.lowercased().contains(" warning:")
            let path=ns.substring(with:m.range(at:2))
            issue=BuildIssue(file:path.hasPrefix("./") ? String(path.dropFirst(2)) : path,line:number,message:message,severity:warning ? .warning : .error)
        } else if let m=global.firstMatch(in:line,range:range) {
            let prefix=ns.substring(with:m.range(at:1)).lowercased()
            issue=BuildIssue(file:"",line:0,message:ns.substring(with:m.range(at:2)),severity:prefix.contains("warning") ? .warning : .error)
        } else if line.hasPrefix("Overfull ") || line.hasPrefix("Underfull ") {
            issue=BuildIssue(file:"",line:0,message:line,severity:.warning)
        } else {continue}
        if !issues.contains(where:{$0.file == issue.file && $0.line == issue.line && $0.message == issue.message && $0.severity == issue.severity}) {issues.append(issue)}
    }
    return issues
}

/// The build's outcome in two lines: the failure strip and the top of the build log show them, and
/// MCP reports them as summary and suggestion. A failure's come from its BuildReason.
struct BuildExplanation {
    let summary:String
    let suggestion:String
    /// The explanation for one compiler message on its own, or nil when no rule recognizes it.
    static func forMessage(_ message:String)->BuildExplanation? {
        BuildReasons.reason(for:message).map{BuildExplanation(summary:$0.title,suggestion:$0.hint)}
    }
}

extension BuildResult {
    var explanation:BuildExplanation {
        if cancelled {return BuildExplanation(summary:"Compilation was stopped.",suggestion:"Compile again when you are ready. Your source has not been changed.")}
        if success {
            let warnings=issues.filter{$0.severity == .warning}.count
            return BuildExplanation(summary:warnings == 0 ? "PDF built successfully." : "PDF built with \(warnings) warning\(warnings == 1 ? "" : "s").",suggestion:warnings == 0 ? "" : "Warnings did not stop the build. Review the messages below and check the PDF.")
        }
        let reason=self.reason ?? BuildReason(title:"The document couldn't be compiled",hint:"Open Details to read the full log.")
        return BuildExplanation(summary:reason.title,suggestion:reason.hint)
    }
}
