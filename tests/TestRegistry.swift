import AppKit

/// A test suite and the files whose behaviour it checks. scripts/test-changed.sh reads this list
/// (through --list-tests) to run only the suites that cover the files a change touches.
struct TestSuite {
    enum Kind {
        /// Runs without a window and returns; throwing fails the suite.
        case headless((TestReport) throws -> Void)
        /// Runs in the app's window after launch; must end with report.finish().
        case window((AppController, TestReport) -> Void)
        /// Opens a fixture project and stays running for the MCP tests (node MCP/tests/integration.mjs),
        /// which the script runs against the app's bridge; the script stops the app afterwards.
        case bridge((AppController, TestReport) -> Void)
    }
    let name: String
    /// The test file that holds the suite; a change to it runs the suite.
    let file: String
    /// Source files the suite checks. An entry ending in "/" covers everything below that folder.
    let covers: [String]
    let kind: Kind
    var kindName: String {
        switch kind { case .headless: return "headless"; case .window: return "window"; case .bridge: return "bridge" }
    }
}

/// Changes to these run every suite: they are shared by all tests or by the whole build.
let sharedTestFiles = ["Sources/main.swift", "Sources/Tuning.swift", "tests/TestKit.swift", "tests/TestRegistry.swift", "scripts/build.sh", "scripts/test-changed.sh"]

let testSuites: [TestSuite] = [
    TestSuite(name:"pdf-import-text",file:"tests/PDFImportTextTests.swift",covers:["tests/PDFImportTests.swift","Sources/PDFImport.swift","Reconstruct/"],kind:.headless(runPDFImportTextTests)),
    TestSuite(name:"pdf-import-ocr",file:"tests/PDFImportOCRTests.swift",covers:["Sources/PDFOCR.swift","Sources/PDFImport.swift","Reconstruct/Sources/Core/OCRData.swift"],kind:.headless(runPDFImportOCRTests)),
    TestSuite(name:"pdf-import-mutations",file:"tests/PDFImportMutationTests.swift",covers:["Sources/PDFImport.swift","Reconstruct/Sources/Compare/"],kind:.headless(runPDFImportMutationTests)),
    TestSuite(name:"pdf-import-safety",file:"tests/PDFImportSafetyTests.swift",covers:["Sources/PDFImport.swift","Reconstruct/Sources/Engine/Metadata.swift","Reconstruct/Sources/Tool/"],kind:.headless(runPDFImportSafetyTests)),
    TestSuite(name:"pdf-import-ui",file:"tests/PDFImportUITests.swift",covers:["Sources/PDFImport.swift","Sources/App.swift","Sources/AgentAPI.swift"],kind:.window(runPDFImportUITests)),
    TestSuite(name:"pdf-import-layout",file:"tests/PDFImportLayoutTests.swift",covers:["Sources/PDFImport.swift","Reconstruct/","tests/PDFImportTests.swift"],kind:.headless(runPDFImportLayoutTests)),
    TestSuite(name:"pdf-import-varied",file:"tests/PDFImportVariedTests.swift",covers:["Sources/PDFImport.swift","Reconstruct/","tests/PDFImportTests.swift"],kind:.headless(runPDFImportVariedTests)),
    TestSuite(name:"pdf-import",file:"tests/PDFImportTests.swift",covers:["Sources/PDFImport.swift","Reconstruct/","Vendor/PDFium/"],kind:.headless(runPDFImportTests)),
    TestSuite(name:"one-copy",file:"tests/SingleCopyTests.swift",covers:["Sources/SingleCopy.swift","Sources/App.swift"],kind:.window(runSingleCopyTests)),
    TestSuite(name:"stalled-folders",file:"tests/StalledFolderTests.swift",covers:["Sources/FolderProbe.swift","Sources/App.swift"],kind:.window(runStalledFolderTests)),
    TestSuite(name:"files",file:"tests/SidebarMoveTests.swift",covers:["Sources/SidebarMoves.swift","Sources/FileActions.swift","Sources/BuildCleanup.swift","Sources/ProjectSidebar.swift","Sources/App.swift"],kind:.window(runSidebarMoveTests)),
    TestSuite(name:"diagnostics",file:"tests/DiagnosticsTests.swift",covers:["Sources/HangDiagnostics.swift","Sources/WorkQueues.swift","Sources/AgentBridge.swift"],kind:.window(runDiagnosticsTests)),
    TestSuite(name:"preview",file:"tests/PreviewTests.swift",covers:["Sources/SyncTeX.swift","Sources/App.swift"],kind:.window(runPreviewTests)),
    TestSuite(name:"tuning",file:"tests/TuningTests.swift",covers:["Sources/Tuning.swift","README.md","SECURITY.md","MCP/server.mjs","MCP/client.mjs","MCP/build.mjs"],kind:.window(runTuningTests)),
    TestSuite(name:"build-failures",file:"tests/BuildFailureTests.swift",covers:["Sources/BuildDiagnostics.swift","Sources/BuildReasons.swift","Sources/FailureStrip.swift","Sources/Compiler.swift","Sources/App.swift","Sources/AgentAPI.swift","Sources/AppPackages.swift","Sources/CompilerMenu.swift"],kind:.window(runBuildFailureTests)),
    TestSuite(name:"spelling",file:"tests/SpellingTests.swift",covers:["Sources/Spelling.swift","Sources/Editor.swift","Sources/App.swift"],kind:.window(runSpellingTests)),
    TestSuite(name:"project-sidebar",file:"tests/ProjectSidebarTests.swift",covers:["Sources/ProjectSidebar.swift","Sources/App.swift","Sources/FileActions.swift"],kind:.window(runProjectSidebarTests)),
    TestSuite(name:"project-storage",file:"tests/ProjectStorageTests.swift",covers:["Sources/ProjectStorage.swift"],kind:.headless(runProjectStorageTests)),
    TestSuite(name:"shortcuts",file:"tests/ShortcutSettingsTests.swift",covers:["Sources/Shortcuts.swift","Sources/App.swift","Sources/CompilerMenu.swift"],kind:.window(runShortcutSettingsTests)),
    TestSuite(name:"snippets",file:"tests/SnippetTests.swift",covers:["Sources/Snippets.swift"],kind:.headless(runSnippetTests)),
    TestSuite(name:"snippets-ui",file:"tests/SnippetTests.swift",covers:["Sources/Snippets.swift","Sources/Editor.swift","Sources/Shortcuts.swift"],kind:.window(runSnippetUITests)),
    TestSuite(name:"package-reading",file:"tests/ShortcutSettingsTests.swift",covers:["Sources/EditorSettings.swift","Sources/PackageBrowser.swift","Sources/PackageDescription.swift"],kind:.window(runPackageReadingTests)),
    TestSuite(name:"editor-settings",file:"tests/EditorSettingsTests.swift",covers:["Sources/EditorSettings.swift","Sources/Editor.swift","Sources/CompilerMenu.swift"],kind:.window(runEditorSettingsTests)),
    TestSuite(name: "compiler", file: "tests/CompilerTests.swift",
              covers: ["Sources/Compiler.swift", "Sources/Sandbox.swift", "Examples/Sample Report/"], kind: .headless(runCompilerTests)),
    TestSuite(name: "missing-packages", file: "tests/MissingPackagesTests.swift",
              covers: ["Sources/Packages.swift"], kind: .headless(runMissingPackageTests)),
    TestSuite(name: "core-fonts", file: "tests/CoreFontTests.swift",
              covers: ["tests/cache-warmup/", "scripts/texcache_audit.py", "Sources/TeXCacheSeed.swift", "Sources/Compiler.swift"], kind: .headless(runCoreFontTests)),
    TestSuite(name: "package-catalog", file: "tests/PackageCatalogTests.swift",
              covers: ["Sources/PackageCatalog.swift", "Vendor/TeXCatalog/", "scripts/make_catalog.py"], kind: .headless(runPackageCatalogTests)),
    TestSuite(name: "package-installer", file: "tests/PackageInstallerTests.swift",
              covers: ["Sources/PackageInstaller.swift", "Sources/PackageCatalog.swift", "Sources/Packages.swift", "Vendor/TeXCatalog/"], kind: .headless(runPackageInstallerTests)),
    TestSuite(name: "package-descriptions", file: "tests/PackageDescriptionTests.swift",
              covers: ["Sources/PackageDescription.swift"], kind: .headless(runPackageDescriptionTests)),
    TestSuite(name: "synctex", file: "tests/SyncTeXTests.swift",
              covers: ["Sources/SyncTeX.swift", "Vendor/SyncTeX/"], kind: .headless(runSyncTeXTests)),
    TestSuite(name: "synctex-ui", file: "tests/SyncTeXUITests.swift",
              covers: ["Sources/SyncTeX.swift", "Sources/Editor.swift", "Vendor/SyncTeX/"], kind: .window(runSyncTeXUITests)),
    TestSuite(name: "file-actions", file: "tests/FileActionTests.swift",
              covers: ["Sources/FileActions.swift","Sources/ProjectSidebar.swift"], kind: .window(runFileActionTests)),
    TestSuite(name: "editor-ui", file: "tests/EditorUITests.swift",
              covers: ["Sources/App.swift", "Sources/Editor.swift", "Examples/Welcome/"], kind: .window(runEditorUITests)),
    TestSuite(name: "window-layout", file: "tests/WindowLayoutTests.swift",
              covers: ["Sources/App.swift", "Sources/Layout.swift", "Sources/Editor.swift", "Sources/ActivityBar.swift", "Sources/CompilerMenu.swift"], kind: .window(runWindowLayoutTests)),
    TestSuite(name: "compiler-menu", file: "tests/CompilerMenuTests.swift",
              covers: ["Sources/CompilerMenu.swift", "Sources/Compiler.swift", "Sources/App.swift"], kind: .window(runCompilerMenuTests)),
    TestSuite(name: "install-bar", file: "tests/InstallBarTests.swift",
              covers: ["Sources/AppPackages.swift", "Sources/Packages.swift", "Sources/PackageInstaller.swift"], kind: .window(runInstallBarTests)),
    TestSuite(name: "package-browser", file: "tests/PackageBrowserTests.swift",
              covers: ["Sources/PackageBrowser.swift", "Sources/PackageDescription.swift", "Sources/PackageCatalog.swift",
                       "Sources/AppPackages.swift", "Sources/ActivityBar.swift", "Sources/PackageInstaller.swift", "Vendor/TeXCatalog/"], kind: .window(runPackageBrowserTests)),
    TestSuite(name: "symbols", file: "tests/SymbolTests.swift", covers: ["Sources/SymbolLibrary.swift", "Sources/AppSymbols.swift", "Vendor/Symbols/", "scripts/make_symbols.py"], kind: .headless(runSymbolLibraryTests)),
    TestSuite(name: "symbols-ui", file: "tests/SymbolTests.swift", covers: ["Sources/SymbolsBrowser.swift", "Sources/AppSymbols.swift", "Sources/ActivityBar.swift"], kind: .window(runSymbolsUITests)),
    TestSuite(name: "agent-bridge", file: "tests/AgentBridgeTests.swift",
              covers: ["Sources/AgentAPI.swift", "Sources/AgentFeatures.swift", "Sources/AgentBridge.swift", "MCP/"], kind: .bridge(startAgentBridgeFixture)),
]

/// Handles --list-tests and --test <name> <folder>. Headless suites run and exit here; window
/// and bridge suites return a start function to call once the app has launched.
func testRequestedOnCommandLine() -> ((AppController) -> Void)? {
    let args = CommandLine.arguments
    if args.contains("--list-tests") {
        print("shared\t-\t\(sharedTestFiles.joined(separator: ";"))")
        for s in testSuites { print("\(s.name)\t\(s.kindName)\t\(([s.file] + s.covers).joined(separator: ";"))") }
        exit(0)
    }
    guard let i = args.firstIndex(of: "--test") else { return nil }
    guard args.count > i + 2, let suite = testSuites.first(where: { $0.name == args[i + 1] }) else {
        fputs("Usage: --test <suite> <results folder>. Suites: \(testSuites.map(\.name).joined(separator: ", "))\n", stderr); exit(2)
    }
    let folder = URL(fileURLWithPath: args[i + 2], isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    let report = TestReport(suite: suite.name, folder: folder)
    switch suite.kind {
    case .headless(let run):
        do { try run(report) } catch { report.fail(error.localizedDescription) }
        report.finish()
    case .window(let run), .bridge(let run):
        // Window tests use a scratch Application Support folder and settings store of their own.
        AppController.testRoot = folder
        UserDefaults.standard.removePersistentDomain(forName: AppController.testDefaultsName)
        // Started from a run-loop timer, not a main-queue block: waitUntil spins the run loop, and
        // main-queue work (such as a build finishing) cannot run inside another main-queue block.
        return { app in Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in run(app, report) } }
    }
}
