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

struct BuildExplanation {
    let summary:String
    let suggestion:String
    static func forMessage(_ message:String)->BuildExplanation? {
        let lower=message.lowercased()
        if lower.contains("undefined control sequence") {
            return Self(summary:"LaTeX did not recognize a command.",suggestion:"Check the command's spelling and whether its required package is loaded. Start at the first error location.")
        }
        if lower.contains("not found") || lower.contains("could not find") || lower.contains("couldn't open") || lower.contains("cannot find") {
            return Self(summary:"A file needed by the document could not be found.",suggestion:"Check the filename, capitalization and path. For a missing .sty or .cls file, check the Packages needed bar.")
        }
        if lower.contains("missing $ inserted") {
            return Self(summary:"LaTeX expected math mode at this point.",suggestion:"Check nearby math delimiters and characters such as _ or ^ used in ordinary prose. The cause may be before the reported line.")
        }
        if lower.contains("runaway argument") || lower.contains("file ended while scanning") || lower.contains("missing } inserted") || lower.contains("ended by ") {
            return Self(summary:"A group or environment may not be closed correctly.",suggestion:"Check matching braces and \\begin/\\end pairs near your last edit. The reported line may be after the original mistake.")
        }
        if lower.contains("unicode character") || lower.contains("not set up for use with latex") {
            return Self(summary:"The selected compiler could not typeset a character.",suggestion:"Check the character and font support. If the document requires Unicode, consider the built-in XeLaTeX or an installed LuaLaTeX engine.")
        }
        return nil
    }
}

extension BuildResult {
    var explanation:BuildExplanation {
        if cancelled {return BuildExplanation(summary:"Compilation was stopped.",suggestion:"Compile again when you are ready. Your source has not been changed.")}
        if success {
            let warnings=issues.filter{$0.severity == .warning}.count
            return BuildExplanation(summary:warnings == 0 ? "PDF built successfully." : "PDF built with \(warnings) warning\(warnings == 1 ? "" : "s").",suggestion:warnings == 0 ? "" : "Warnings did not stop the build. Review the messages below and check the PDF.")
        }
        switch failure {
        case .timeout: return BuildExplanation(summary:"Compilation exceeded its time limit.",suggestion:"Check for a recursive command or TeX loop near recent edits. Simplify the document and compile again.")
        case .launch: return BuildExplanation(summary:"The compiler could not be started.",suggestion:"Check the selected compiler in Settings. If it uses TeX Live, verify that installation is still available. See the full log for the system error.")
        case .missingPDF: return BuildExplanation(summary:"The compiler finished without producing a PDF.",suggestion:"Check that the main document contains typeset content and that the selected engine produces PDF output. See the full log below.")
        case .invalidPDF: return BuildExplanation(summary:"The compiler produced a PDF that could not be opened.",suggestion:"Compile again. If this repeats, inspect the full log and check the selected compiler before using or exporting its output.")
        default: break
        }
        if let first=issues.first(where:{$0.severity == .error}) {
            if let known=BuildExplanation.forMessage(first.message) {return known}
        } else if let known=BuildExplanation.forMessage(log) {return known}
        return BuildExplanation(summary:"The document could not be compiled.",suggestion:"Start with the first error below. If no source location is available, the full log contains the compiler's explanation.")
    }
}
