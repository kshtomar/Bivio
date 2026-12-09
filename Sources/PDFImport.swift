import AppKit
import PDFKit
import UniformTypeIdentifiers

final class PDFImportCancellation {
    private let lock = NSLock()
    private var requested = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return requested }
    func cancel() { lock.lock(); requested = true; lock.unlock() }
}

/// Reconstruction runs in a separate, sandboxed process. Only its private staging folder is
/// writable; a successful result is moved into a previously nonexistent project folder.
enum PDFImport {
    struct Result { let project: URL; let report: [String: Any] }
    static func run(input: URL, destination: URL, timeout: Double = Tuning.PDFImport.timeout, cancellation: PDFImportCancellation? = nil) throws -> Result {
        guard cancellation?.cancelled != true else { throw AgentError("IMPORT_CANCELLED", "PDF import was cancelled") }
        guard timeout.isFinite, timeout > 0 else { throw AgentError("IMPORT_TIMEOUT", "PDF import time limit expired") }
        let deadline = Date().addingTimeInterval(timeout)
        let fm = FileManager.default
        guard input.isFileURL, destination.isFileURL else { throw AgentError("INVALID_ARGUMENT", "Use local file paths") }
        guard !fm.fileExists(atPath: destination.path),
              (try? fm.destinationOfSymbolicLink(atPath: destination.path)) == nil else { throw AgentError("ALREADY_EXISTS", "Choose a new project folder") }
        let parent = destination.deletingLastPathComponent()
        guard (try? parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw AgentError("NOT_FOUND", "The destination's parent folder must exist") }
        let input = input.standardizedFileURL.resolvingSymlinksInPath()
        guard let attributes = try? fm.attributesOfItem(atPath: input.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? NSNumber, bytes.int64Value <= Tuning.PDFImport.maxInputBytes,
              let pdf = PDFDocument(url: input), !pdf.isLocked, pdf.pageCount > 0, pdf.pageCount <= Tuning.PDFImport.maxPages else {
            throw AgentError("INVALID_PDF", "Choose an unlocked PDF with 1–2000 pages, up to 128 MB")
        }
        guard Sandbox.isAvailable, let resources = Bundle.main.resourceURL else { throw AgentError("IMPORT_UNAVAILABLE", "The import sandbox is unavailable") }
        let helper = resources.appendingPathComponent("Reconstruct/pdf2tex")
        guard fm.isExecutableFile(atPath: helper.path) else { throw AgentError("IMPORT_UNAVAILABLE", "The PDF reconstruction helper is missing") }
        let staging = parent.appendingPathComponent(".bivio-import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        var recognitionFailures: [String] = []
        let ocr = try PDFOCR.recognize(pdf, deadline: deadline, cancellation: cancellation, failures: &recognitionFailures)
        let ocrFile = staging.appendingPathComponent("ocr.json")
        if !ocr.isEmpty {
            let data = try JSONEncoder().encode(ocr)
            guard data.count <= PDFOCRPage.maxEncodedBytes else {
                throw AgentError("IMPORT_LIMIT", "Recognized text exceeds the import limit; split this PDF into smaller documents")
            }
            try data.write(to: ocrFile)
        }
        let output = staging.appendingPathComponent("project", isDirectory: true)
        let log = staging.appendingPathComponent("helper.log")
        fm.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forUpdating: log)
        defer { try? handle.close() }
        var sandbox = Sandbox()
        sandbox.readable = [input, helper.deletingLastPathComponent()]
        sandbox.writable = [staging]; sandbox.temporary = staging
        sandbox.executables = [helper]; sandbox.cpuSeconds = max(1, Int(timeout)); sandbox.allowProcessFork = false
        let (executable, arguments) = sandbox.wrap(helper, ["reconstruct", input.path, "-o", output.path, "--engine", "xelatex", "--json"])
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        var environment = Sandbox.cleanEnvironment(ProcessInfo.processInfo.environment)
        environment["TMPDIR"] = staging.path
        // Ignore an inherited override; only this import's native recognition data is allowed.
        environment.removeValue(forKey: "BIVIO_PDF_OCR_FILE")
        if !ocr.isEmpty { environment["BIVIO_PDF_OCR_FILE"] = ocrFile.path }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = handle; process.standardError = handle
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        var finished = false
        while cancellation?.cancelled != true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            if exited.wait(timeout: .now() + min(0.05, remaining)) == .success { finished = true; break }
        }
        if !finished {
            if process.isRunning { process.terminate() }
            let grace = Date().addingTimeInterval(2)
            while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            if cancellation?.cancelled == true { throw AgentError("IMPORT_CANCELLED", "PDF import was cancelled; no project was created") }
            throw AgentError("IMPORT_TIMEOUT", "PDF reconstruction exceeded its time limit; no project was created")
        }
        process.waitUntilExit()
        guard cancellation?.cancelled != true else { throw AgentError("IMPORT_CANCELLED", "PDF import was cancelled; no project was created") }
        guard process.terminationStatus == 0 else {
            // Read through our original descriptor: the helper cannot redirect this read by
            // replacing the log pathname with a symlink. Bound the read even after a huge log.
            let end = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: end > UInt64(Tuning.PDFImport.logTailBytes) ? end - UInt64(Tuning.PDFImport.logTailBytes) : 0)
            let message = String(decoding: (try? handle.read(upToCount: Tuning.PDFImport.logTailBytes)) ?? Data(), as: UTF8.self)
            throw AgentError("IMPORT_FAILED", "PDF reconstruction failed: " + String(message.suffix(1800)))
        }
        guard (try? fm.attributesOfItem(atPath: staging.path)[.type]) as? FileAttributeType == .typeDirectory else {
            throw AgentError("UNSAFE_IMPORT_OUTPUT", "The import staging folder was replaced")
        }
        var report = try validateOutput(output)
        if !recognitionFailures.isEmpty {
            // The helper sees only what recognition found, so on its own it reports such a page as
            // having no text. Say that recognition failed there, and why.
            report["warnings"] = (report["warnings"] as? [String] ?? []) + recognitionFailures.map { "Text recognition failed on \($0)" }
            report["ocrFailures"] = recognitionFailures
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("import-report.json"))
        }
        let settings = output.appendingPathComponent(".bivio", isDirectory: true)
        try fm.createDirectory(at: settings, withIntermediateDirectories: false)
        try JSONSerialization.data(withJSONObject: ["main": "main.tex", "engine": "builtin"]).write(to: settings.appendingPathComponent("project.json"))
        // moveItem refuses an existing destination, including one created while the helper ran.
        try fm.moveItem(at: output, to: destination)
        return Result(project: destination, report: report)
    }

    /// The helper's sandbox is not a reason to trust its output paths. Reject links and unknown
    /// entries before the native app writes project settings or opens source outside that sandbox.
    static func validateOutput(_ output: URL) throws -> [String: Any] {
        let fm = FileManager.default
        func reject() -> AgentError { AgentError("UNSAFE_IMPORT_OUTPUT", "The helper produced unsafe, incomplete or oversized project files") }
        func attributes(_ url: URL, directory: Bool = false, maxBytes: Int = 0) throws -> [FileAttributeKey: Any] {
            let values = try fm.attributesOfItem(atPath: url.path)
            guard values[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
                  (values[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { throw reject() }
            if !directory {
                guard (values[.referenceCount] as? NSNumber)?.intValue == 1,
                      let size = values[.size] as? NSNumber, size.int64Value >= 0, size.int64Value <= maxBytes else { throw reject() }
            }
            return values
        }
        _ = try attributes(output, directory: true)
        let entries = try fm.contentsOfDirectory(atPath: output.path)
        guard Set(entries).isSubset(of: ["main.tex", "import-report.json", "images"]),
              entries.contains("main.tex"), entries.contains("import-report.json") else { throw reject() }
        let source = output.appendingPathComponent("main.tex"), reportFile = output.appendingPathComponent("import-report.json")
        _ = try attributes(source, maxBytes: Tuning.PDFImport.maxSourceBytes)
        _ = try attributes(reportFile, maxBytes: Tuning.PDFImport.maxReportBytes)
        guard let text = try? String(contentsOf: source, encoding: .utf8),
              text.contains("\\documentclass"), text.contains("\\begin{document}"), text.contains("\\end{document}") else { throw reject() }
        if entries.contains("images") {
            let folder = output.appendingPathComponent("images")
            _ = try attributes(folder, directory: true)
            let images = try fm.contentsOfDirectory(atPath: folder.path)
            guard images.count <= Tuning.PDFImport.maxAssets else { throw reject() }
            var bytes: Int64 = 0
            for image in images {
                guard image.range(of: #"^image[0-9]+\.(png|jpg)$"#, options: .regularExpression) != nil else { throw reject() }
                let values = try attributes(folder.appendingPathComponent(image), maxBytes: Tuning.PDFImport.maxAssetBytes)
                bytes += (values[.size] as! NSNumber).int64Value
                guard bytes <= Tuning.PDFImport.maxAssetBytes else { throw reject() }
            }
        }
        guard let report = try JSONSerialization.jsonObject(with: Data(contentsOf: reportFile)) as? [String: Any] else { throw reject() }
        return report
    }
}

extension AppController {
    @objc func importPDF() {
        guard !pdfImporting, !isBuilding, !isInstalling, saveCurrent() else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]; panel.allowsMultipleSelection = false
        panel.message = "Reconstruct editable LaTeX, extracted images and TikZ drawings from a PDF. Scans use text recognition; complex layouts and math may need corrections."
        guard panel.runModal() == .OK, let input = panel.url else { return }
        let target = NSSavePanel(); target.title = "Import PDF as LaTeX Project"
        target.nameFieldStringValue = input.deletingPathExtension().lastPathComponent + " LaTeX"
        target.message = "Choose a new project folder. The original PDF is left in place."
        guard target.runModal() == .OK, let destination = target.url else { return }
        do { try beginPDFImport(input: input, destination: destination) { [weak self] result in
            if case .failure(let error) = result { self?.alert("Could not import PDF", error.localizedDescription) }
        } } catch { alert("Could not import PDF", error.localizedDescription) }
    }

    func beginPDFImport(input: URL, destination: URL, done: @escaping AgentReply) throws {
        guard !pdfImporting, !isBuilding, !isInstalling else { throw AgentError("BUSY", "Wait for the current import, build or package installation") }
        guard NSApp.modalWindow == nil, window.attachedSheet == nil else { throw AgentError("DIALOG_OPEN", "Close the current dialog before importing") }
        try agentSafeSave()
        let token = session, expected = revision
        let cancellation = PDFImportCancellation(); pdfImportCancellation = cancellation
        pdfImporting = true; status.stringValue = "Reconstructing PDF as editable LaTeX…"
        WorkQueues.pdfImport.async { [weak self] in
            let result = Result { try PDFImport.run(input: input, destination: destination, cancellation: cancellation) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pdfImporting = false; self.pdfImportCancellation = nil
                if self.terminateAfterPDFImport {
                    self.terminateAfterPDFImport = false
                    NSApp.reply(toApplicationShouldTerminate: true)
                    return
                }
                switch result {
                case .failure(let error): self.status.stringValue = "PDF import failed"; done(.failure(error))
                case .success(let imported):
                    // Keep any work the user began while reconstruction was running in place.
                    var opened = false
                    if self.session == token, self.revision == expected, !self.dirty, !self.isBuilding, !self.isInstalling,
                       NSApp.modalWindow == nil, self.window.attachedSheet == nil {
                        self.trustProject(imported.project); self.openProject(imported.project, byAgent: true)
                        opened = self.project?.standardizedFileURL == imported.project.standardizedFileURL
                    }
                    let warnings = imported.report["warnings"] as? [String] ?? []
                    self.status.stringValue = opened ? (warnings.isEmpty ? "PDF imported — review the reconstructed source" : "PDF imported — \(warnings.count) notices in import-report.json") : "PDF project created; your current work is still open"
                    done(.success(["project_path": imported.project.path, "opened": opened, "report": imported.report,
                                   "warnings": warnings, "state": self.agentState()]))
                }
            }
        }
    }
}

extension AppController {
    /// Normal Quit first saves source, then waits for helper shutdown and staging cleanup.
    func stopPDFImportBeforeTermination() -> NSApplication.TerminateReply {
        guard pdfImporting else { return .terminateNow }
        terminateAfterPDFImport = true; pdfImportCancellation?.cancel()
        return .terminateLater
    }
}
