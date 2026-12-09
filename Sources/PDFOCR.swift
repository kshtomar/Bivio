import Foundation
import PDFKit
import Vision
import CoreText

/// Vision uses native graphics services that the untrusted PDF parser cannot access. Keep OCR
/// in the native orchestration stage and pass only recognized text/rectangles to that parser.
enum PDFOCR {
    static func recognize(_ document: PDFDocument, deadline: Date, cancellation: PDFImportCancellation?) throws -> [PDFOCRPage] {
        var failures: [String] = []
        return try recognize(document, deadline: deadline, cancellation: cancellation, failures: &failures)
    }
    /// failures gets one entry per page recognition couldn't read, with the reason ("page 2: …").
    /// A page it read and found no text on is not one.
    static func recognize(_ document: PDFDocument, deadline: Date, cancellation: PDFImportCancellation?, failures: inout [String]) throws -> [PDFOCRPage] {
        var pages: [PDFOCRPage] = [], characters = 0
        for index in 0..<document.pageCount {
            guard cancellation?.cancelled != true else { throw AgentError("IMPORT_CANCELLED", "PDF import was cancelled") }
            guard Date() < deadline else { throw AgentError("IMPORT_TIMEOUT", "PDF text recognition exceeded its time limit") }
            guard let page = document.page(at: index), page.numberOfCharacters == 0 else { continue }
            guard let image = renderForRecognition(page) else { failures.append("page \(index + 1): it couldn't be drawn for recognition"); continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.progressHandler = { request, _, _ in
                if cancellation?.cancelled == true || Date() >= deadline { request.cancel() }
            }
            // A recognition failure is reported by the helper as unrecoverable text; it must not
            // cause otherwise valid embedded images and vector paths to be lost.
            do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) }
            catch {
                if cancellation?.cancelled == true { throw AgentError("IMPORT_CANCELLED", "PDF import was cancelled") }
                if Date() >= deadline { throw AgentError("IMPORT_TIMEOUT", "PDF text recognition exceeded its time limit") }
                failures.append("page \(index + 1): \(error.localizedDescription)")
                continue
            }
            var lines: [PDFOCRLine] = (request.results ?? []).prefix(10000).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.1,
                      !candidate.string.isEmpty, candidate.string.count <= 8192 else { return nil }
                let rect = observation.boundingBox
                var words: [PDFOCRWord] = []
                let text = candidate.string
                let expression = try! NSRegularExpression(pattern: #"\S+"#)
                for match in expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                    guard let range = Range(match.range, in: text), let observation = try? candidate.boundingBox(for: range) else { continue }
                    words.append(PDFOCRWord(text: String(text[range]), x: observation.boundingBox.minX, width: observation.boundingBox.width))
                }
                return PDFOCRLine(text: text, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, confidence: Double(candidate.confidence), words: words.isEmpty ? nil : words)
            }
            // OCR rectangles include padding and vary with ascenders/descenders. Estimate a
            // point size from recognized word advances instead of treating box height as an em.
            let bodyHeights = lines.filter { $0.text.count > 25 }.map { $0.height }.sorted()
            let bodyHeight = bodyHeights.isEmpty ? nil : bodyHeights[bodyHeights.count / 2]
            let pageWidth = page.bounds(for: .cropBox).width
            for i in lines.indices {
                let bold = bodyHeight.map { lines[i].height > 1.25 * $0 } ?? false
                let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, 100, nil)
                var fittedText = lines[i].text, fittedWidth = lines[i].width
                // Fit the whole line: Vision's individual word rectangles can include adjacent
                // whitespace. A section number has extra layout space, so fit its title alone.
                if bold, let words = lines[i].words, words.count > 1,
                   words[0].text.range(of: #"^[0-9]+(?:\.[0-9]+)*$"#, options: .regularExpression) != nil {
                    let title = Array(words.dropFirst())
                    fittedText = title.map { $0.text }.joined(separator: " ")
                    if let left = title.map({ $0.x }).min(), let right = title.map({ $0.x + $0.width }).max() { fittedWidth = right - left }
                }
                let attributed = NSAttributedString(string: fittedText, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                let fittedLine = CTLineCreateWithAttributedString(attributed)
                let width = CTLineGetTypographicBounds(fittedLine, nil, nil, nil)
                if width > 0 {
                    let size = min(144, max(4, fittedWidth * pageWidth * 100 / width))
                    lines[i].fontSize = size
                    let ascent = CTLineGetImageBounds(fittedLine, nil).maxY * size / 100
                    let height = page.bounds(for: .cropBox).height
                    lines[i].baseline = max(0, min(1, lines[i].y + lines[i].height - ascent / height))
                }
                lines[i].bold = bold
            }
            characters += lines.reduce(0) { $0 + $1.text.utf8.count }
            guard characters <= 2_000_000 else { throw AgentError("TOO_LARGE", "Recognized PDF text exceeds the import limit") }
            if !lines.isEmpty { pages.append(PDFOCRPage(index: index, lines: lines)) }
        }
        return pages
    }
    static func renderForRecognition(_ page: PDFPage) -> CGImage? {
        guard page.pageRef != nil else { return nil }
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { return nil }
        let scale = min(2, 2500 / max(box.width, box.height))
        let width = max(1, Int((box.width * scale).rounded())), height = max(1, Int((box.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Draw at an explicit pixel scale. CGPDFPage's fitting transform can leave an
        // upscaled destination letterboxed, making small text unnecessarily hard to recognize.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

}
