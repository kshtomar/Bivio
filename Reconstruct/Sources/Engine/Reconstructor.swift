import Foundation

struct ReconstructOptions {
    var imageFolder = "images"
    var mainName = "main.tex"
    var maxPages = 2000
    var maxPathsPerFigure = 6000
    var engine: String?               // force pdflatex / xelatex / lualatex for the preamble
}

struct ReconstructionOutput {
    var tex: String
    var files: [(path: String, data: Data)]
    var engine: String
    var report: [String: Any]
}

/// The whole pipeline: layout → elements → LaTeX.
final class Reconstructor {
    let source: PDFSource
    let layout: DocumentLayout
    let meta: SourceMetadata
    let math: MathBuilder
    let inline: InlineRenderer
    let options: ReconstructOptions
    var elements: [Element] = []
    var files: [(path: String, data: Data)] = []
    var warnings: [String] = []
    var packages = Set<String>()
    var colorDefinitions: [String: RGBA] = [:]
    var hasChapters = false
    var titleElement: Element?
    var equationCounter = 0
    var footnoteRuleY: [Int: Double] = [:]
    var consumedRules: [Int: Set<Int>] = [:]     // page → indices of rules used up
    var headingStyles: [String: Int] = [:]       // font style key → level
    var bibLabels: [String: String] = [:]        // "[3]" → key
    var stats: [String: Int] = [:]
    var imagePaths: [String: String] = [:]
    var titleLatex: (String, String, String)?
    var equationLabels = Set<String>()
    var equationCounterReset: (Int, Int)?
    var tikzLibraries = Set<String>()
    var indentEvidence = 0
    var parskipGaps: [Double] = []

    /// Equation numbers like (2.3): numbered within sections.
    lazy var numberWithinSection: Bool = {
        for e in elements {
            guard case .paragraph(let parts, _, _) = e.kind else { continue }
            for p in parts {
                if case .display(let d) = p, let n = d.rows.compactMap({ $0.number }).first {
                    return n.range(of: #"^[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
                }
            }
        }
        return false
    }()

    init(url: URL, options: ReconstructOptions = ReconstructOptions()) throws {
        source = try PDFSource(url: url)
        self.options = options
        layout = DocumentLayout(source: source, withImages: true, maxPages: options.maxPages)
        meta = SourceMetadata.read(source)
        math = MathBuilder(layout: layout)
        SizeCommands.scale = layout.metrics.fontScale
        inline = InlineRenderer(layout: layout, math: math)
    }

    func run() -> ReconstructionOutput {
        analyze()
        let tex = write()
        var report: [String: Any] = [:]
        report["pages"] = layout.pages.count
        report["engine"] = chosenEngine
        report["packages"] = Array(packages).sorted()
        report["metadataPackages"] = meta.packages.map { $0.name }
        report["warnings"] = warnings
        report["stats"] = stats
        report["bodySize"] = layout.metrics.size
        report["mathFailures"] = math.failures
        return ReconstructionOutput(tex: tex, files: files, engine: chosenEngine, report: report)
    }

    var chosenEngine: String {
        if let e = options.engine { return e }
        if let e = meta.engine { return e }
        // OpenType fonts other than Latin Modern mean fontspec, hence XeLaTeX.
        if layout.styles.contains(where: { $0.opentype && $0.math == nil }) { return "xelatex" }
        return "pdflatex"
    }
}
