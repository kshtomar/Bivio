import Foundation

/// Bivio's tunable values — timings, limits and sizes — in one place. Change a value here and
/// the whole app follows: the editor, previews, compiler, sandbox limits, package installs, the
/// agent bridge, and the MCP server. scripts/build.sh writes the values the MCP server needs to
/// MCP/tuning.json (`Bivio --print-tuning`), and the server's build bundles that file in, so the
/// server never keeps its own copies. Tests use these names, and check that the README and the
/// Help text quote the current values.
///
/// These are build-time constants, not preferences: nothing outside the source (a document, an
/// agent, another app) can loosen a limit.
enum Tuning {

    /// Typing, autosave and the editor's own housekeeping.
    enum Editing {
        /// After the last keystroke, the edit is saved and, with Auto Compile on, compiled. A compile
        /// usually takes well under a second now that it reuses the last build's .aux files, so this
        /// wait was the larger part of the delay before the PDF updates.
        static let autosaveDelay: TimeInterval = 0.4
        /// Syntax colouring, line numbers and the outline refresh this long after typing stops.
        static let highlightDelay: TimeInterval = 0.18
        /// The whole document is spell-checked again this long after typing stops.
        static let spellingDelay: TimeInterval = 0.4
        /// The Symbols search waits this long after typing stops.
        static let symbolSearchDelay: TimeInterval = 0.18
        /// Font sizes offered for the source editor and package descriptions (points).
        static let fontSizes: ClosedRange<Int> = 10...32
        /// Size used when no size is saved, or a saved one is unreadable.
        static let defaultFontSize = 13
    }

    /// PDF reconstruction resource limits, including the helper-to-app handoff.
    enum PDFImport {
        static let timeout: TimeInterval = 120
        static let maxInputBytes = 128 << 20
        static let maxPages = 2000
        static let maxSourceBytes = 32 << 20
        static let maxReportBytes = 1 << 20
        static let maxAssetBytes = 512 << 20
        static let maxAssets = 2000
        static let logTailBytes = 8192
    }

    /// The PDF preview.
    enum Preview {
        /// Smallest and largest zoom (1 = 100%).
        static let zoomRange: ClosedRange<Double> = 0.25...4
    }

    /// Open projects and their build folders.
    enum Projects {
        /// How often the open project is checked for files changed by another app or an assistant.
        static let externalChangeCheckInterval: TimeInterval = 2
        /// Build folders kept per project in .bivio/builds (the one shown in the preview is always kept).
        static let keptBuilds = 12
        /// Most files looked at when checking a project for outside changes.
        static let maxScannedFiles = 5000
        /// Projects remembered as opened by the user (agents may reopen these without asking).
        static let rememberedProjects = 200
    }

    /// Project folders that stop answering (iCloud Drive, network or external disks); see FolderProbe.
    enum Files {
        /// The main thread waits at most this long to learn whether the project folder answers.
        static let answerTimeout: TimeInterval = 0.5
        /// An answer counts for this long, so saving while typing doesn't ask every time.
        static let answerReuse: TimeInterval = 1
    }

    /// Compiling, and the helpers that run in the sandbox.
    enum Compile {
        /// A build that runs longer than this is stopped and reported as a timeout.
        static let timeout: TimeInterval = 120
        /// Previews of package descriptions stop sooner: they are small and shown while browsing.
        static let previewTimeout: TimeInterval = 30
        /// Extra processor time each compiler process may use beyond `timeout` (seconds). The kernel
        /// enforces the total even if Bivio quits or crashes, so a runaway compile can't outlive it.
        static let processorTimeMargin = 60
        /// How often a running build is checked for its timeout or a Stop.
        static let checkInterval: TimeInterval = 0.05
        /// The SyncTeX helper is stopped after this long while Bivio runs…
        static let syncTeXTimeout: TimeInterval = 5
        /// …and by the kernel after this much processor time, even if Bivio doesn't.
        static let syncTeXProcessorSeconds = 30
    }

    /// Installing packages from CTAN.
    enum Packages {
        /// Largest archive accepted; far above any TeX Live package.
        static let maxArchiveBytes = 256 << 20
        /// Most packages one install may bring, dependencies included.
        static let maxPackagesPerInstall = 60
        /// Rounds of "load it, fetch what's still missing" before giving up.
        static let dependencyRounds = 6
        /// A download that gets no data for this long fails…
        static let downloadIdleTimeout: TimeInterval = 60
        /// …and so does one that takes longer than this in all.
        static let downloadTotalTimeout: TimeInterval = 300
    }

    /// The agent bridge (local socket) and the MCP server that AI agents use.
    enum Agents {
        /// Largest request the app accepts on its socket.
        static let maxRequestBytes = 4 << 20
        /// Largest reply the MCP server accepts from the app.
        static let maxResponseBytes = 8 << 20
        /// The app stops waiting for the rest of a request after this long (whole seconds).
        static let requestReadTimeout = 10
        /// A request the app hasn't started within this long is refused as expired.
        static let requestLifetime: TimeInterval = 180
        /// The MCP server waits this long for a reply: a little longer than a request may live.
        static let replyWait: TimeInterval = requestLifetime + 5
        /// When Bivio isn't running, the MCP server opens it and waits this long for its socket…
        static let appLaunchWait: TimeInterval = 10
        /// …trying to connect this often.
        static let appLaunchRetryInterval: TimeInterval = 0.25
        /// How often a waiting agent call checks whether its build has finished.
        static let buildCheckInterval: TimeInterval = 0.05
        /// Largest source file agents may read, write or create (bytes of UTF-8).
        static let maxSourceBytes = 2_000_000
        /// Most PDF text returned by get_pdf_text (characters).
        static let maxPDFTextCharacters = 500_000
        /// Most of the compiler log returned by get_build_log: its last this-many characters.
        static let maxBuildLogCharacters = 200_000
        /// Most edits in one apply_edit call.
        static let maxEditsPerCall = 1000
        /// Longest search query.
        static let maxQueryCharacters = 1000
        /// Package and symbol searches: default and largest number of results.
        static let defaultSearchResults = 20
        static let maxSearchResults = 100
        /// Handwritten symbol recognition: default and largest number of matches, and input limits.
        static let defaultSymbolMatches = 10
        static let maxSymbolMatches = 50
        static let maxStrokes = 32
        static let maxPointsPerStroke = 2048
        static let maxCoordinate = 1_000_000.0
        /// Most agent connections open at once. When full, the oldest one still sending its request
        /// is closed to make room, so idle connections can't lock out a real request.
        static let maxOpenConnections = 16
        /// A reply the agent doesn't take within this long is abandoned and its connection closed.
        static let replyWriteTimeout: TimeInterval = 30
    }

    /// Starting Bivio when another copy may be running (Sources/SingleCopy.swift).
    enum Launch {
        /// A launch that finds Bivio already running waits at most this long to learn which process
        /// it is (the running Bivio writes its ID right after taking the lock); otherwise it starts.
        static let runningCopyWait: TimeInterval = 0.5
    }

    /// The hang watchdog (HangDiagnostics), which writes reports to ~/Library/Logs/Bivio.
    enum Diagnostics {
        /// How often the watchdog checks the main thread and the thread count.
        static let checkInterval: TimeInterval = 1
        /// The main thread counts as stalled after not answering for this long; a report is written.
        static let mainStallSeconds: TimeInterval = 3
        /// A report is written when Bivio has this many threads. In normal use it has about 5 to 30;
        /// macOS gives an app 64 worker threads for background work, and a hang followed when they
        /// were all stuck.
        static let threadWarningCount = 48
        /// At most one thread-count report in this long.
        static let threadReportCooldown: TimeInterval = 600
        /// Seconds of call stacks `sample` records for each report.
        static let sampleSeconds = 2
        /// `sample` is stopped if it hasn't finished in this long.
        static let sampleTimeout: TimeInterval = 20
        /// Reports kept; older ones are deleted.
        static let keptReports = 10
    }

    /// The values the MCP server and its command-line client use, as JSON with sorted keys. Written
    /// to MCP/tuning.json by scripts/build.sh; never edit that file by hand.
    static func mcpJSON() -> String {
        let values: [String: Any] = [
            "_source": "Generated by scripts/build.sh from Sources/Tuning.swift (Bivio --print-tuning). Edit that file, not this one.",
            "agents": [
                "maxRequestBytes": Agents.maxRequestBytes,
                "maxResponseBytes": Agents.maxResponseBytes,
                "requestLifetimeSeconds": Agents.requestLifetime,
                "replyWaitSeconds": Agents.replyWait,
                "appLaunchWaitSeconds": Agents.appLaunchWait,
                "appLaunchRetrySeconds": Agents.appLaunchRetryInterval,
                "maxSourceBytes": Agents.maxSourceBytes,
                "maxBuildLogCharacters": Agents.maxBuildLogCharacters,
                "maxEditsPerCall": Agents.maxEditsPerCall,
                "maxQueryCharacters": Agents.maxQueryCharacters,
                "maxSearchResults": Agents.maxSearchResults,
                "maxSymbolMatches": Agents.maxSymbolMatches,
                "maxStrokes": Agents.maxStrokes,
                "maxPointsPerStroke": Agents.maxPointsPerStroke,
                "maxCoordinate": Agents.maxCoordinate,
            ],
            "editing": ["minFontSize": Editing.fontSizes.lowerBound, "maxFontSize": Editing.fontSizes.upperBound],
            "preview": ["minZoom": Preview.zoomRange.lowerBound, "maxZoom": Preview.zoomRange.upperBound],
        ]
        let data = try! JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
        return String(data: data, encoding: .utf8)! + "\n"
    }
}
