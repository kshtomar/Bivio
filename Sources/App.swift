import AppKit
import PDFKit
import UniformTypeIdentifiers
import os

let accent = NSColor.controlAccentColor
func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular) -> NSTextField {
    let v = NSTextField(labelWithString: text); v.font = .systemFont(ofSize: size, weight: weight); return v
}
func button(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action); b.bezelStyle = .rounded; return b
}
func stack(_ views: [NSView], vertical: Bool = false, spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views); s.orientation = vertical ? .vertical : .horizontal
    s.alignment = vertical ? .leading : .centerY; s.spacing = spacing; return s
}
func inset(_ child: NSView, top: CGFloat = 10, side: CGFloat = 12, bottom: CGFloat = 10) -> NSView {
    let host = NSView(); child.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(child)
    NSLayoutConstraint.activate([child.leadingAnchor.constraint(equalTo: host.leadingAnchor,constant:side),
        child.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-side),
        child.topAnchor.constraint(equalTo:host.topAnchor,constant:top),
        child.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-bottom)])
    return host
}
func column(_ top: NSView, _ content: NSView, footer: NSView? = nil) -> NSView {
    var views=[top,NSBox.separator(),content]
    if let footer=footer {views += [NSBox.separator(),footer]}
    top.setContentHuggingPriority(.required,for:.vertical)
    return fillColumn(views)
}
extension NSBox { static func separator() -> NSBox { let b = NSBox(); b.boxType = .separator; return b } }

final class AppController: NSObject, NSApplicationDelegate, NSTextViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSTextFieldDelegate {
    var window: NSWindow!
    var splitController: EditorSplitController!
    var logHeight:NSLayoutConstraint!
    var exportMenuItem:NSMenuItem!
    var pageIndicator:NSView!
    var pageNumberMenuItem:NSMenuItem!
    var lineRuler:LineRuler!
    var initialMainFile:URL?
    var agentBridge:BivioAgentBridge?
    /// Answers "may an agent open this folder?" instead of asking the user (tests only).
    var agentProjectApproval:((URL,@escaping (Bool)->Void)->Void)?
    /// Answers Build → Delete Old Builds' confirmation (count, bytes) instead of asking (tests only).
    var confirmBuildCleanup:((Int,Int64)->Bool)?
    var agentBuildGeneration=0

    let editor = LatexEditor()
    let pdf = SyncPDFView()
    let fileTable = ProjectFileTable()
    let outlineTable = NSTableView()
    let fileTitle = label("SOURCE", size: 11, weight: .semibold)
    let projectTitle = label("Bivio", size: 14, weight: .semibold)
    let status = label("Open a project to get started", size: 11)
    let cursorLabel = label("Ln 1, Col 1", size: 11)
    let pdfStatus = label("PDF PREVIEW", size: 11, weight: .semibold)
    let pageLabel = label("No PDF yet", size: 11)
    let auto = NSMenuItem(title:"Auto Compile",action:nil,keyEquivalent:"")
    var compileMenuItem:NSMenuItem!
    var stopMenuItem:NSMenuItem!
    var sidebarRows:[ProjectSidebarRow]=[]
    var expandedFolders=Set<String>()
    var pendingCreation:PendingProjectCreation?
    weak var creationField:NSTextField?
    var outlineScroll:NSScrollView!
    var outlineHeight:NSLayoutConstraint!
    var outlineButton:NSButton!
    let progress = NSProgressIndicator()
    let logText = NSTextView()
    var logBox: NSView!
    var logMenuItem:NSMenuItem!
    var editorScroll: NSScrollView!
    var project: URL?
    var main: URL?
    var current: URL?
    var files: [URL] = []
    var outline: [(String,Int)] = []
    var dirty = false
    var changing = false
    var loadedText = ""
    var revision = 0
    var session = UUID()
    var pdfImportCancellation: PDFImportCancellation?
    var terminateAfterPDFImport = false
    var pdfImporting = false
    var isBuilding = false
    var buildAgain = false
    var saveTimer: Timer?
    /// The hang watchdog (see HangDiagnostics); not started during test runs.
    var hangDiagnostics: HangDiagnostics?
    /// Where diagnostic reports go: ~/Library/Logs/Bivio (a test run uses its own folder).
    var diagnosticsFolder: URL {
        if let root=AppController.testRoot {return root.appendingPathComponent("Logs")}
        return fm.urls(for:.libraryDirectory,in:.userDomainMask)[0].appendingPathComponent("Logs/Bivio")
    }
    var highlightTimer: Timer?
    var pollTimer: Timer?
    /// Asks whether a project folder answers before the main thread touches it (see FolderProbe).
    let folderProbe=FolderProbe()
    /// The project folder didn't answer last time it was asked (shown in the status line).
    var folderStalled=false
    /// A change check is running on WorkQueues.files; no second one starts meanwhile.
    var pollInFlight=false
    /// A project waiting for its folder to answer before it opens (see openProjectWhenAnswering).
    var waitingToOpen:URL?
    /// Answers "quit without saving?" when the folder won't take the edits (tests only).
    var confirmQuitWithoutSaving:(()->Bool)?
    /// Another Bivio that takes this launch (see SingleCopy); this one then quits without opening anything.
    var handOverTo:URL?
    /// Files this launch was asked to open, passed on to handOverTo.
    var handOverFiles:[URL]=[]
    var fingerprints: [String:String] = [:]
    var lastGoodPDF: URL?
    var lastCompiledRevision = -1
    var pendingForward:(URL,Int)?
    var syncRequest=UUID()
    var pendingExport = false
    var exportedPDF:URL?
    var issueList: [BuildIssue] = []
    var savedLog = ""
    var lastBuildResult: BuildResult?
    var compiler: Compiler!
    var packages: PackageInventory!
    /// The project's TeX engine, kept in .bivio/project.json. Built-in unless the user picks a TeX Live one.
    var engine: TeXEngine = .builtin
    /// TeX Live on this Mac, if any; looked for at launch and each time the Compiler menu opens.
    var texLive: TeXLive?
    let enginePopup = NSPopUpButton()
    let defaultEnginePopup = NSPopUpButton()
    var settingsWindow: NSWindow?
    var editorSettings: EditorSettingsController?
    let settingsTabs=NSTabView()
    var shortcutSettings:ShortcutSettingsController?
    /// Packages that installed but load only with a TeX Live engine: file → note shown in the Packages view.
    lazy var engineNotes: [String: String] = prefs.dictionary(forKey:"engineNotes") as? [String:String] ?? [:] {
        didSet {prefs.set(engineNotes,forKey:"engineNotes")}
    }
    /// Packages the last failed build needs but that are not installed. Shown in the Install bar.
    var missingPackages: [MissingPackage] = []
    /// Set only by the Install button: the next build may download packages.
    var downloadNextBuild = false
    var installBar: NSView!
    /// Says why the last build failed, above the PDF (see FailureStrip.swift).
    var failureStrip: BuildFailureStrip?
    weak var failureStripWell: NSColorWell?
    let installLabel = NSTextField(wrappingLabelWithString: "")
    var installButton: NSButton!
    var packageBrowser: PackageBrowserController?
    lazy var catalog: PackageCatalog? = Bundle.main.resourceURL.flatMap{try? PackageCatalog(url:$0.appendingPathComponent("PackageCatalog.json"))}
    lazy var ledger = InstallLedger(url:support.appendingPathComponent("Installed Packages.json"))
    /// The view switcher down the left edge: Editor (the default) and Packages, one click each.
    var activityBar: NSView!
    /// Height of every pane's header row (Files, editor, preview, Packages) so their lines align.
    let headerHeight: CGFloat = 48
    var filesTab: ActivityTab!
    var packagesTab: ActivityTab!
    var symbolsTab: ActivityTab!
    var symbolsBrowser:SymbolsBrowserController?
    lazy var symbolLibrary:SymbolLibrary? = Bundle.main.resourceURL.flatMap{try? SymbolLibrary(folder:$0.appendingPathComponent("Symbols"))}
    /// A project PDF or image shown in the preview pane in place of the compiled PDF.
    var viewingFile: URL?
    var viewingBar: NSView!
    let viewingLabel = label("", size: 12)
    /// True while the Packages window installs a package; builds wait for it.
    var isInstalling = false
    var logVisible = false
    var zoomFit = true
    let fm = FileManager.default
    /// Set by the test runner before launch. Tests then use this folder in place of Application
    /// Support (package cache, examples, install list) and their own settings store, so a test run
    /// never touches the user's projects, packages or preferences.
    static var testRoot: URL?
    static let testDefaultsName = "local.bivio.editor.tests"
    var prefs: UserDefaults { AppController.testRoot == nil ? .standard : (UserDefaults(suiteName:AppController.testDefaultsName) ?? .standard) }
    var support: URL {
        if let root=AppController.testRoot {return root.appendingPathComponent("Application Support")}
        return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Bivio")
    }
    var projectManifest: URL? { project?.appendingPathComponent(".bivio/project.json") }
    /// Packages installed from CTAN, flat in one folder every engine searches.
    var packageFolder: URL { support.appendingPathComponent("Packages") }
    func makeCompiler() {
        compiler = Compiler(binary:Bundle.main.resourceURL!.appendingPathComponent("tectonic"),cache:support.appendingPathComponent("TeXCache"),packageFolder:packageFolder,texLive:texLive,texLiveData:support.appendingPathComponent("TeXLive"))
    }

    func migrateFromLaTeXWorkbench() {
        guard AppController.testRoot == nil else{return}
        // First the settings saved under Bivio's earlier app ID (they are newer than LaTeX Workbench's
        // and include its "already migrated" flag, so stale Workbench settings never come back).
        let preferences=fm.urls(for:.libraryDirectory,in:.userDomainMask)[0].appendingPathComponent("Preferences")
        migrateEarlierAppIDSettings(earlierAppIDSettingsDomains(in:preferences).compactMap{UserDefaults.standard.persistentDomain(forName:$0)},prefs:prefs)
        migrateRenamedApp(oldSupport:fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LaTeX Workbench"),
                          newSupport:support,oldSettings:UserDefaults.standard.persistentDomain(forName:"local.latexworkbench.editor"),prefs:prefs)
    }

    /// Runs before AppKit delivers any file to open: another Bivio may take this launch (SingleCopy).
    func applicationWillFinishLaunching(_ notification: Notification) {decideHandOver()}
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let handOverTo {handOver(to:handOverTo);return}   // opens nothing here: no project, settings or agent socket
        migrateFromLaTeXWorkbench()
        do {
            let cache = support.appendingPathComponent("TeXCache")
            try fm.createDirectory(at:support,withIntermediateDirectories:true)
            // The first launch copies the seed; later ones add files a newer seed brought (fonts, core files).
            if let seed = Bundle.main.resourceURL?.appendingPathComponent("TeXCache") {try TeXCacheSeed.apply(seed:seed,to:cache)}
            texLive = TeXLive.find()
            makeCompiler()
            packages = PackageInventory(cache:cache,packageFolder:packageFolder)
            if AppController.testRoot == nil,let previous=UserDefaults(suiteName:"local.folio.editor") {
                for key in ["lastProject","auto"] where prefs.object(forKey:key) == nil {
                    if let value=previous.object(forKey:key) {prefs.set(value,forKey:key)}
                }
            }
            setupMenu(); setupWindow(); applyEditorPreferences();refreshShortcutMenus()
            auto.state = prefs.object(forKey:"auto") == nil || prefs.bool(forKey:"auto") ? .on : .off
            let args = ProcessInfo.processInfo.arguments
            // The agent bridge and the watchdog start first: they don't need the project, and keep
            // working while Bivio waits for a project folder that isn't answering.
            // Always Agent/bivio.sock (where the MCP server looks), whatever the app's ID.
            let socketPath: String
            if let i=args.firstIndex(of:"--agent-socket"),args.count>i+1 {socketPath=args[i+1]}
            else {socketPath=support.appendingPathComponent("Agent/bivio.sock").path}
            do {agentBridge=try BivioAgentBridge(app:self,path:socketPath)}
            catch {fputs("Bivio agent bridge: \(error.localizedDescription)\n",stderr)}
            if AppController.testRoot == nil {hangDiagnostics=HangDiagnostics(folder:diagnosticsFolder);hangDiagnostics?.start()}
            if let i = args.firstIndex(of:"--project"), args.count > i+1 {
                openProjectWhenAnswering(URL(fileURLWithPath:args[i+1]))
            } else if let path = prefs.string(forKey:"lastProject") {
                openProjectWhenAnswering(URL(fileURLWithPath:path))
            } else { openExample("Welcome") }
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
            pollTimer = Timer.scheduledTimer(withTimeInterval:Tuning.Projects.externalChangeCheckInterval,repeats:true) { [weak self] _ in self?.pollFiles() }
        } catch { alert("Could not start Bivio",error.localizedDescription) }
    }
    func setupMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(title:"Bivio"); appItem.submenu = appMenu
        addMenu(appMenu,"About Bivio",#selector(about),"")
        appMenu.addItem(.separator()); addMenu(appMenu,"Settings…",#selector(showSettings),",")
        appMenu.addItem(.separator()); addMenu(appMenu,"Quit Bivio",#selector(quit),"q")
        let file = NSMenu(title:"File"); let fi = NSMenuItem(); fi.title="File"; fi.submenu=file; menu.addItem(fi)
        addMenu(file,"New Project…",#selector(newProject),"n")
        addMenu(file,"Open Project or TeX File…",#selector(openPanel),"o")
        addMenu(file,"Import PDF as LaTeX Project…",#selector(importPDF),"")
        addMenu(file,"New File",#selector(newFile),"",shift:false)
        addMenu(file,"New Folder",#selector(newFolder),"")
        addMenu(file,"Save",#selector(saveAction),"s")
        file.addItem(.separator()); addMenu(file,"Editor",#selector(showEditorTab),"1"); addMenu(file,"Packages",#selector(showPackagesTab),"2");addMenu(file,"Symbols",#selector(showSymbolsTab),"3")
        file.addItem(.separator()); addMenu(file,"Export PDF…",#selector(exportPDF),"e");exportMenuItem=file.items.last
        addMenu(file,"Reveal Project in Finder",#selector(revealProject),"")
        addMenu(file,"Reveal Exported PDF in Finder",#selector(revealExport),"")
        file.addItem(.separator()); addMenu(file,"Open Welcome Project",#selector(welcomeExample),"")
        addMenu(file,"Open Sample Report",#selector(sampleReportExample),"")
        let edit = NSMenu(title:"Edit"); let ei=NSMenuItem(); ei.title="Edit"; ei.submenu=edit; menu.addItem(ei)
        for (title,action,key) in [("Undo",Selector(("undo:")),"z"),("Redo",Selector(("redo:")),"Z"),
            ("Cut",#selector(NSText.cut(_:)),"x"),("Copy",#selector(NSText.copy(_:)),"c"),
            ("Paste",#selector(NSText.paste(_:)),"v"),("Select All",#selector(NSText.selectAll(_:)),"a")] {
            edit.addItem(withTitle:title,action:action,keyEquivalent:key)
        }
        let find=NSMenuItem(title:"Find…",action:#selector(NSTextView.performFindPanelAction(_:)),keyEquivalent:"f")
        find.tag=NSTextFinder.Action.showFindInterface.rawValue; edit.addItem(find)
        let build=NSMenu(title:"Build"); let bi=NSMenuItem(); bi.title="Build"; bi.submenu=build; menu.addItem(bi)
        build.autoenablesItems=false
        addMenu(build,"Recompile",#selector(compileAction),"\r");compileMenuItem=build.items.last;compileMenuItem.representedObject="compile"
        auto.target=self;auto.action=#selector(toggleAutoCompile);build.addItem(auto)
        addMenu(build,"Stop Compilation",#selector(cancelBuild),".");stopMenuItem=build.items.last;stopMenuItem.isEnabled=false
        build.addItem(.separator())
        addMenu(build,"Delete Old Builds…",#selector(deleteOldBuilds),"")
        let view=NSMenu(title:"View");let vi=NSMenuItem();vi.title="View";vi.submenu=view;menu.insertItem(vi,at:3)
        addMenu(view,"Zoom In",#selector(zoomIn),"+")
        addMenu(view,"Zoom Out",#selector(zoomOut),"-")
        addMenu(view,"Fit PDF to Window",#selector(fitPDF),"")
        view.addItem(.separator())
        addMenu(view,"Show Page Number",#selector(togglePageNumber),"");pageNumberMenuItem=view.items.last
        pageNumberMenuItem.state=prefs.bool(forKey:"showPageNumber") ? .on : .off
        addMenu(view,"Build Log",#selector(toggleLog),"l");logMenuItem=view.items.last
        let navigation=NSMenu(title:"Navigate");let ni=NSMenuItem();ni.title="Navigate";ni.submenu=navigation;menu.addItem(ni)
        addMenu(navigation,"Show Cursor in PDF",#selector(showCursorInPDF),"j")
        addMenu(navigation,"Show PDF Selection in Source",#selector(showPDFSelectionInSource),"J")
        let insert=NSMenu(title:"Insert"); let ii=NSMenuItem(); ii.title="Insert"; ii.submenu=insert; menu.addItem(ii)
        for shortcut in LatexShortcut.all where shortcut.id != "compile" {
            let item=NSMenuItem(title:shortcut.title,action:#selector(insertLatexCommand(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=shortcut.id;insert.addItem(item)
        }
        let help=NSMenu(title:"Help"); let hi=NSMenuItem(); hi.title="Help"; hi.submenu=help; menu.addItem(hi)
        addMenu(help,"Bivio Quick Start",#selector(showHelp),"?")
        help.addItem(.separator())
        addMenu(help,"Show Diagnostic Reports",#selector(showDiagnosticReports),"")
        addMenu(help,"Save Diagnostic Report Now",#selector(saveDiagnosticReport),"")
        NSApp.mainMenu=menu
    }
    func addMenu(_ menu:NSMenu,_ title:String,_ action:Selector,_ key:String,shift:Bool=false) {
        let item=NSMenuItem(title:title,action:action,keyEquivalent:key); item.target=self; menu.addItem(item)
    }
    func setupWindow() {
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:1440,height:900),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="Bivio"; window.minSize=NSSize(width:1000,height:680); window.center(); window.delegate=self
        window.isReleasedWhenClosed=false
        let host=NSView(frame:NSRect(x:0,y:0,width:1440,height:900))
        window.contentView=host
        if AppController.testRoot == nil {window.setFrameAutosaveName("BivioMainWindow")}
        if let screen=window.screen {
            let available=screen.visibleFrame
            window.setContentSize(NSSize(width:min(1440,available.width-40),height:min(900,available.height-65)))
            window.center()
        }
        splitController=EditorSplitController(sidebar:makeSidebar(),editor:makeEditor(),preview:makePreview())
        let split=splitController.view
        makeLog()
        status.textColor = .secondaryLabelColor;cursorLabel.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let bottom=inset(stack([flexibleSpace(),cursorLabel]),top:7,side:14,bottom:7)
        bottom.heightAnchor.constraint(equalToConstant:30).isActive=true
        let root=fillColumn([split,logBox,NSBox.separator(),bottom])
        let bar=makeActivityBar()
        for view in [bar,root] {host.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo:host.leadingAnchor),bar.topAnchor.constraint(equalTo:host.topAnchor),bar.bottomAnchor.constraint(equalTo:host.bottomAnchor),
            root.leadingAnchor.constraint(equalTo:bar.trailingAnchor),root.trailingAnchor.constraint(equalTo:host.trailingAnchor),root.topAnchor.constraint(equalTo:host.topAnchor),root.bottomAnchor.constraint(equalTo:host.bottomAnchor)])
        DispatchQueue.main.async {
            self.window.contentView?.layoutSubtreeIfNeeded()
            self.splitController.splitView.setPosition(240,ofDividerAt:0)
            self.splitController.splitView.setPosition(max(540,self.splitController.splitView.bounds.width*0.58),ofDividerAt:1)
        }
        NotificationCenter.default.addObserver(forName:.PDFViewPageChanged,object:pdf,queue:.main) { [weak self] _ in self?.updatePage() }
    }
    func makeSidebar() -> NSView {
        let heading=label("Files",size:12,weight:.semibold); heading.textColor = .secondaryLabelColor
        let header=inset(stack([heading,flexibleSpace()]),top:8,side:10,bottom:8)
        header.heightAnchor.constraint(equalToConstant:headerHeight).isActive=true
        fileTable.contextMenuForRow={ [weak self] row in self?.fileContextMenu(for:row) }
        fileTable.navigateFolder={ [weak self] expand in self?.navigateSidebarFolder(expand:expand) }
        configureSidebarDragAndDrop()
        let fs=NSScrollView();configureTable(fileTable);fs.documentView=fileTable;fs.hasVerticalScroller=true
        outlineButton=NSButton(title:"Outline",target:self,action:#selector(toggleOutline))
        outlineButton.bezelStyle = .inline;outlineButton.isBordered=false;outlineButton.alignment = .left
        outlineButton.font = .systemFont(ofSize:12,weight:.semibold);outlineButton.imagePosition = .imageLeading
        let outHead=inset(outlineButton,top:8,side:10,bottom:8)
        outHead.heightAnchor.constraint(equalToConstant:36).isActive=true
        outlineScroll=NSScrollView();configureTable(outlineTable);outlineScroll.documentView=outlineTable;outlineScroll.hasVerticalScroller=true
        outlineHeight=outlineScroll.heightAnchor.constraint(equalToConstant:170);outlineHeight.isActive=true
        applyOutlineVisibility()
        return column(header,fillColumn([fs,NSBox.separator(),outHead,outlineScroll]))
    }
    func configureTable(_ t:NSTableView) {
        let c=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("name")); t.addTableColumn(c)
        t.headerView=nil; t.rowHeight=31; t.dataSource=self; t.delegate=self
        t.style = .plain;t.backgroundColor = .controlBackgroundColor
        t.allowsEmptySelection=true;t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        t.autoresizingMask=[.width];c.resizingMask = .autoresizingMask
        c.minWidth=80;c.width=200
        t.intercellSpacing=NSSize(width:0,height:2)
        t.setAccessibilityLabel(t === fileTable ? "Project files" : "Document outline")
    }
    func makeEditor() -> NSView {
        editorScroll=NSScrollView();editorScroll.contentView=SourceClipView();editorScroll.hasHorizontalScroller=false;editorScroll.horizontalScrollElasticity = .none; editorScroll.hasVerticalScroller=true; editorScroll.autohidesScrollers=true
        editorScroll.drawsBackground=true
        editor.isRichText=false; editor.isAutomaticQuoteSubstitutionEnabled=false
        editor.isAutomaticDashSubstitutionEnabled=false; editor.isAutomaticTextReplacementEnabled=false
        editor.isAutomaticSpellingCorrectionEnabled=false; editor.isContinuousSpellCheckingEnabled=true
        editor.isGrammarCheckingEnabled=false
        editor.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        editor.textContainerInset=NSSize(width:12,height:16)
        editor.isVerticallyResizable=true; editor.isHorizontallyResizable=false
        editor.autoresizingMask=[.width]; editor.minSize=NSSize(width:0,height:0)
        editor.maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize=NSSize(width:0,height:CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView=true; editor.allowsUndo=true
        editor.usesFindBar=true; editor.isIncrementalSearchingEnabled=true
        editor.delegate=self; editor.onSave={ [weak self] in self?.saveAction() }
        editor.onNavigateToPDF={ [weak self] index in self?.navigateToPDF(index:index) }
        editor.toolTip="Double click a word to show it in the PDF"
        editor.setAccessibilityLabel("LaTeX source editor")
        editorScroll.documentView=editor
        let ruler=LineRuler(editor:editor,scroll:editorScroll);lineRuler=ruler
        // The gutter is outside the scroll view, so it cannot cover source text
        // when AppKit retile operations or display scaling change.
        let editorHost=NSView()
        for view in [ruler,editorScroll!] {editorHost.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([ruler.leadingAnchor.constraint(equalTo:editorHost.leadingAnchor),ruler.topAnchor.constraint(equalTo:editorHost.topAnchor),ruler.bottomAnchor.constraint(equalTo:editorHost.bottomAnchor),ruler.widthAnchor.constraint(equalToConstant:46),editorScroll.leadingAnchor.constraint(equalTo:ruler.trailingAnchor),editorScroll.topAnchor.constraint(equalTo:editorHost.topAnchor),editorScroll.bottomAnchor.constraint(equalTo:editorHost.bottomAnchor),editorScroll.trailingAnchor.constraint(equalTo:editorHost.trailingAnchor)])
        editorScroll.contentView.postsBoundsChangedNotifications=true
        NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,object:editorScroll.contentView,queue:.main) { _ in ruler.needsDisplay=true }
        let spacer=flexibleSpace()
        fileTitle.lineBreakMode = .byTruncatingMiddle
        fileTitle.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let head=inset(stack([fileTitle,spacer]),top:9,side:12,bottom:9)
        head.heightAnchor.constraint(equalToConstant:headerHeight).isActive=true
        return column(head,editorHost)
    }
    func makePreview() -> NSView {
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped=false
        enginePopup.target=self; enginePopup.action=#selector(engineChosen(_:)); enginePopup.autoenablesItems=false
        enginePopup.toolTip="Compiler: the TeX engine this project builds with"
        enginePopup.setAccessibilityLabel("Compiler")
        enginePopup.menu?.delegate=self
        enginePopup.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        // Fixed width: a popup otherwise grows to its widest item (the TeX Live location line).
        enginePopup.widthAnchor.constraint(equalToConstant:168).isActive=true
        fillEngineMenu()
        let row=stack([label("Preview",size:11,weight:.semibold),flexibleSpace(),progress],spacing:8)
        let buildbar=inset(row,top:9,side:12,bottom:9)
        buildbar.heightAnchor.constraint(equalToConstant:headerHeight).isActive=true
        pdf.autoScales=true; pdf.displayMode = .singlePageContinuous; pdf.displayDirection = .vertical
        pdf.backgroundColor = .underPageBackgroundColor
        pdf.minScaleFactor=CGFloat(Tuning.Preview.zoomRange.lowerBound);pdf.maxScaleFactor=CGFloat(Tuning.Preview.zoomRange.upperBound)
        // A pinch or other manual zoom turns PDFKit's fitting off. Remember that, so the next build
        // keeps the chosen zoom instead of snapping back to fit, and Fit PDF to Window brings it back.
        NotificationCenter.default.addObserver(forName:.PDFViewScaleChanged,object:pdf,queue:.main){[weak self] _ in
            guard let self,self.zoomFit,!self.pdf.autoScales else{return}
            self.zoomFit=false
        }
        pdf.onNavigateToSource={ [weak self] page,point in self?.navigateToSource(page:page,point:point) }
        pdf.toolTip="Triple click the PDF to jump to its LaTeX source"
        pdf.setAccessibilityLabel("Compiled PDF preview")
        return column(buildbar,makePreviewBody())
    }
    /// Above the PDF: the failure strip (hidden until a build fails) and the Install bar (hidden until
    /// a build needs packages that aren't installed).
    func makePreviewBody() -> NSView {
        installButton=button("Install",self,#selector(installMissingPackages)); installButton.bezelColor=accent
        installButton.setContentCompressionResistancePriority(.required,for:.horizontal)
        installLabel.font = .systemFont(ofSize:12)
        installLabel.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let icon=NSImageView(image:NSImage(systemSymbolName:"shippingbox",accessibilityDescription:"Packages")!)
        icon.contentTintColor = .secondaryLabelColor
        let bar=inset(stack([icon,installLabel,flexibleSpace(),installButton],spacing:8),top:8,side:12,bottom:8)
        bar.wantsLayer=true; bar.layer?.backgroundColor=NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        bar.isHidden=true; installBar=bar
        let back=button("Back to Document PDF",self,#selector(backToDocumentPDF))
        back.setContentCompressionResistancePriority(.required,for:.horizontal)
        let fileIcon=NSImageView(image:NSImage(systemSymbolName:"doc.richtext",accessibilityDescription:"File")!)
        fileIcon.contentTintColor = .secondaryLabelColor
        viewingLabel.lineBreakMode = .byTruncatingMiddle
        viewingLabel.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let viewing=inset(stack([fileIcon,viewingLabel,flexibleSpace(),back],spacing:8),top:8,side:12,bottom:8)
        viewing.wantsLayer=true; viewing.layer?.backgroundColor=NSColor.secondaryLabelColor.withAlphaComponent(0.08).cgColor
        viewing.isHidden=true; viewingBar=viewing
        let preview=NSView()
        pageIndicator=PageIndicatorView();let badge=pageIndicator as! PageIndicatorView
        badge.material = .hudWindow;badge.blendingMode = .withinWindow;badge.state = .active
        badge.wantsLayer=true;badge.layer?.cornerRadius=8;badge.layer?.masksToBounds=true
        badge.addSubview(pageLabel);pageLabel.translatesAutoresizingMaskIntoConstraints=false
        pageLabel.font = .monospacedDigitSystemFont(ofSize:11,weight:.medium)
        pageLabel.setAccessibilityLabel("PDF page number")
        for child in [pdf,badge] as [NSView] {preview.addSubview(child);child.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([pdf.leadingAnchor.constraint(equalTo:preview.leadingAnchor),pdf.trailingAnchor.constraint(equalTo:preview.trailingAnchor),pdf.topAnchor.constraint(equalTo:preview.topAnchor),pdf.bottomAnchor.constraint(equalTo:preview.bottomAnchor),badge.centerXAnchor.constraint(equalTo:preview.centerXAnchor),badge.bottomAnchor.constraint(equalTo:preview.bottomAnchor,constant:-14),pageLabel.leadingAnchor.constraint(equalTo:badge.leadingAnchor,constant:12),pageLabel.trailingAnchor.constraint(equalTo:badge.trailingAnchor,constant:-12),pageLabel.topAnchor.constraint(equalTo:badge.topAnchor,constant:6),pageLabel.bottomAnchor.constraint(equalTo:badge.bottomAnchor,constant:-6)])
        badge.isHidden=true
        let failure=makeFailureStrip()
        let body=NSStackView(views:[failure,bar,viewing,preview]);body.orientation = .vertical;body.spacing=0;body.distribution = .fill
        for child in [failure,bar,viewing,preview] {child.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true}
        preview.setContentHuggingPriority(.init(1),for:.vertical)
        return body
    }
    func makeLog() {
        logText.isEditable=false; logText.isSelectable=true; logText.font = .monospacedSystemFont(ofSize:11,weight:.regular)
        logText.textContainerInset=NSSize(width:12,height:8); logText.delegate=self
        let scroll=NSScrollView(); scroll.documentView=logText; scroll.hasVerticalScroller=true
        let title=label("BUILD OUTPUT",size:10,weight:.semibold)
        let close=button("Hide",self,#selector(toggleLog))
        let header=inset(stack([title,flexibleSpace(),close]),top:5,side:12,bottom:5)
        header.heightAnchor.constraint(equalToConstant:34).isActive=true
        let content=column(header,scroll)
        logBox=NSView();logBox.wantsLayer=true;logBox.layer?.masksToBounds=true
        logBox.addSubview(content);content.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo:logBox.topAnchor),content.leadingAnchor.constraint(equalTo:logBox.leadingAnchor),content.trailingAnchor.constraint(equalTo:logBox.trailingAnchor),content.heightAnchor.constraint(equalToConstant:200)])
        logHeight=logBox.heightAnchor.constraint(equalToConstant:0);logHeight.isActive=true
        logBox.isHidden=true
    }
    func numberOfRows(in tableView:NSTableView)->Int { tableView === fileTable ? sidebarRows.count : outline.count }
    // Dragging rows of the Files sidebar (see SidebarMoves.swift); the outline doesn't drag.
    func tableView(_ tableView:NSTableView,pasteboardWriterForRow row:Int)->NSPasteboardWriting? {
        tableView === fileTable ? sidebarPasteboardWriter(row:row) : nil
    }
    func tableView(_ tableView:NSTableView,validateDrop info:NSDraggingInfo,proposedRow row:Int,proposedDropOperation operation:NSTableView.DropOperation)->NSDragOperation {
        tableView === fileTable ? validateSidebarDrop(info,row:row,operation:operation) : []
    }
    func tableView(_ tableView:NSTableView,acceptDrop info:NSDraggingInfo,row:Int,dropOperation operation:NSTableView.DropOperation)->Bool {
        tableView === fileTable && acceptSidebarDrop(info,row:row,operation:operation)
    }
    func tableView(_ tableView:NSTableView,heightOfRow row:Int)->CGFloat {
        tableView === fileTable && sidebarRows.indices.contains(row) && sidebarRows[row].pending && pendingCreation?.error != nil ? 53 : 31
    }
    func tableView(_ t:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        let cell=NSTableCellView(); let title=label("",size:12)
        title.lineBreakMode = .byTruncatingMiddle;title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);title.translatesAutoresizingMaskIntoConstraints=false
        cell.addSubview(title); cell.textField=title
        if t === fileTable {
            return sidebarCell(row:row)
        } else {
            title.stringValue=outline[row].0;title.toolTip=outline[row].0
            title.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:10).isActive=true
        }
        NSLayoutConstraint.activate([title.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-6),title.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification) {
        guard !changing, let table=notification.object as? NSTableView else { return }
        // Shift- and Command-clicks only build a selection of several items (to drag together); a
        // plain click on one item opens the file or opens and closes the folder, as before.
        let extending=NSApp.currentEvent.map{!$0.modifierFlags.intersection([.shift,.command]).isEmpty && $0.type == .leftMouseDown} ?? false
        if table === fileTable, table.selectedRowIndexes.count == 1, !extending, sidebarRows.indices.contains(table.selectedRow) {
            let row=sidebarRows[table.selectedRow]
            if row.pending {focusCreationField()} else if row.directory {toggleSidebarFolder(row.url)} else {selectFile(row.url)}
        }
        if table === outlineTable, table.selectedRow >= 0, table.selectedRow < outline.count { goLine(outline[table.selectedRow].1) }
    }
    func relative(_ url:URL)->String {
        guard let p=project else { return url.lastPathComponent }
        return url.path.hasPrefix(p.path+"/") ? String(url.path.dropFirst(p.path.count+1)) : url.lastPathComponent
    }
    func sourceFiles(_ root:URL)->[URL] {
        guard let e=fm.enumerator(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles]) else {return []}
        var result:[URL]=[]
        for case let url as URL in e {
            let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            // A link to a file outside the project isn't the project's: editing and saving it
            // would change that outside file.
            if values?.isSymbolicLink == true,!isInsideProject(url,root:root) {continue}
            if values?.isDirectory != true {result.append(url)}
            if result.count >= 3000 { break }
        }
        return result.sorted { a,b in
            if a.pathExtension == "tex" && b.pathExtension != "tex" {return true}
            if a.pathExtension != "tex" && b.pathExtension == "tex" {return false}
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
    }
    func snapshot(_ root:URL)->[String:String] {
        var values:[String:String]=[:]
        guard let e=fm.enumerator(at:root,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey],options:[.skipsHiddenFiles]) else{return values}
        for case let u as URL in e {
            guard isInsideProject(u,root:root) else{e.skipDescendants();continue}
            if let v=try? u.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]) {
                values[u.path]="\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(v.fileSize ?? 0)"
            }
            if values.count >= Tuning.Projects.maxScannedFiles {break}
        }
        return values
    }
    func refreshFiles() {
        guard let project=project else{return}
        files=sourceFiles(project);refreshSidebar()
    }
    /// Opens a folder (or the folder of a .tex file). Folders the user opens become trusted, so
    /// an agent may reopen them later without asking (see agentOpenProject).
    func openProject(_ url:URL,byAgent:Bool=false) {
        guard saveCurrent() else{return}
        guard folderProbe.responds(url.deletingLastPathComponent()) else {
            status.stringValue="Can't open \(url.lastPathComponent): its folder isn't answering (iCloud Drive or its disk may be stalled). Try again in a moment."
            return
        }
        waitingToOpen=nil   // opening a project ends any wait for another to answer
        var isDir:ObjCBool=false; guard fm.fileExists(atPath:url.path,isDirectory:&isDir) else{return}
        let root=isDir.boolValue ? url : url.deletingLastPathComponent()
        do {try migrateProjectStorage(in:root)}
        catch {alert("Could not open project",error.localizedDescription);return}
        if !byAgent {trustProject(root)}
        compiler?.cancel(); session=UUID(); buildAgain=false; missingPackages=[]; downloadNextBuild=false; updateInstallBar()
        cancelProjectCreation();expandedFolders.removeAll()
        project=root
        files=sourceFiles(project!)
        let manifest=projectManifest.flatMap{try? Data(contentsOf:$0)}.flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:String]}
        // The project's own settings file may name its main document; a downloaded project could
        // name one outside itself ("../../elsewhere.tex"), so it must be a .tex file inside.
        let savedMain=manifest?["main"].map{project!.appendingPathComponent($0)}.flatMap{$0.pathExtension.lowercased() == "tex" && isInsideProject($0,root:root) ? $0 : nil}
        engine=manifest?["engine"].flatMap(TeXEngine.init(rawValue:)) ?? (manifest == nil ? availableDefaultEngine : .builtin); fillEngineMenu()
        main = !isDir.boolValue && url.pathExtension == "tex" ? url :
            (savedMain.flatMap{fm.fileExists(atPath:$0.path) ? $0 : nil} ?? files.first{ $0.pathExtension == "tex" && (try? String(contentsOf:$0,encoding:.utf8))?.contains("\\documentclass") == true } ?? files.first{$0.pathExtension == "tex"})
        current=nil;dirty=false;loadedText="";lastBuildResult=nil;issueList=[];savedLog="";lastCompiledRevision = -1;pendingForward=nil;syncRequest=UUID();pendingExport=false;exportedPDF=nil;lastGoodPDF=nil;exportMenuItem?.isEnabled=false;pdf.document=nil;viewingFile=nil;viewingBar?.isHidden=true;updatePage();updateFailureStrip()
        projectTitle.stringValue=project!.lastPathComponent; window.title="\(project!.lastPathComponent) — Bivio"
        window.representedURL=project; prefs.set(project!.path,forKey:"lastProject")
        refreshFiles()
        if let main=main {selectFile(main)} else if let first=files.first(where:{!isProjectPreviewFile($0)}) {selectFile(first)} else {setEditor(""); fileTitle.stringValue="No source file"}
        fingerprints=snapshot(project!); storeManifest()
        if let main=main {exportMenuItem.toolTip="Save \(main.deletingPathExtension().lastPathComponent).pdf beside \(main.lastPathComponent)"}
        status.stringValue="\(project!.lastPathComponent)"
        if main != nil {requestBuild()}
    }
    func selectFile(_ url:URL) {
        if isProjectPreviewFile(url) {guard projectFolderAnswers("Can't show \(url.lastPathComponent) yet") else{return};openProjectPreview(url);return}
        guard current?.standardizedFileURL.path != url.standardizedFileURL.path else{revealSidebarFile(url);return}
        guard saveCurrent() else{return}
        guard projectFolderAnswers("Can't open \(url.lastPathComponent) yet") else{return}
        do {
            let source=try String(contentsOf:url,encoding:.utf8)
            current=url; loadedText=source; dirty=false; setEditor(source)
            fileTitle.stringValue=relative(url); updateOutline(); updateCursor()
            changing=true
            revealSidebarFile(url)
            changing=false
        } catch {alert("Could not open file",error.localizedDescription)}
    }
    /// Shows a project PDF or image in the preview pane, in this window. The source editor
    /// keeps its file; "Back to Document PDF" returns to the compiled PDF.
    func openProjectPreview(_ url:URL) {
        let document:PDFDocument?
        if url.pathExtension.lowercased() == "pdf" {document=PDFDocument(url:url)}
        else if let image=NSImage(contentsOf:url),let page=PDFPage(image:image) {let d=PDFDocument();d.insert(page,at:0);document=d}
        else {document=nil}
        guard let document else {status.stringValue="Could not show \(url.lastPathComponent): it isn't a readable PDF or image";return}
        viewingFile=url; pdf.document=document; pdf.autoScales=true; updatePage()
        revealSidebarFile(url)
        viewingLabel.stringValue="Showing \(relative(url))"; viewingBar.isHidden=false
        status.stringValue="Showing \(url.lastPathComponent)"
    }
    @objc func backToDocumentPDF() {
        guard viewingFile != nil else{return}
        viewingFile=nil; viewingBar.isHidden=true
        pdf.document=lastGoodPDF.flatMap{PDFDocument(url:$0)}
        if zoomFit {pdf.autoScales=true}
        updatePage()
        if let current=current {revealSidebarFile(current)}
    }
    func setEditor(_ text:String) {
        changing=true; editor.string=text;editor.setSelectedRange(NSRange(location:0,length:0)); editor.highlight(); editor.undoManager?.removeAllActions()
        editorScroll.contentView.scroll(to:.zero);editorScroll.reflectScrolledClipView(editorScroll.contentView)
        lineRuler?.needsDisplay=true; changing=false
    }
    func textDidChange(_ notification:Notification) {
        guard !changing,notification.object as? NSTextView === editor else{return}
        dirty=true; revision += 1; fileTitle.stringValue=(current.map{relative($0)} ?? "Source")+" •"
        window.isDocumentEdited=true; status.stringValue="Editing…"
        highlightTimer?.invalidate(); highlightTimer=Timer.scheduledTimer(withTimeInterval:Tuning.Editing.highlightDelay,repeats:false){[weak self] _ in
            self?.editor.highlight(); self?.lineRuler?.needsDisplay=true; self?.updateOutline()
        }
        saveTimer?.invalidate(); saveTimer=Timer.scheduledTimer(withTimeInterval:Tuning.Editing.autosaveDelay,repeats:false){[weak self] _ in
            guard let self=self,self.saveCurrent() else{return}
            if self.auto.state == .on {self.requestBuild()}
        }
    }
    func textViewDidChangeSelection(_ notification:Notification) {if notification.object as? NSTextView === editor {updateCursor()} }
    func updateCursor() {
        let ns=editor.string as NSString; let p=min(editor.selectedRange().location,ns.length)
        let prefix=ns.substring(to:p); let line=prefix.filter{$0 == "\n"}.count+1
        let range=ns.lineRange(for:NSRange(location:p,length:0)); cursorLabel.stringValue="Ln \(line), Col \(p-range.location+1) • UTF-8"
    }
    func updateOutline() {
        let regex=try! NSRegularExpression(pattern:#"(?m)^\s*\\(section|subsection|subsubsection|chapter)\*?\{([^}\n]+)\}"#)
        let ns=editor.string as NSString
        outline=regex.matches(in:editor.string,range:NSRange(location:0,length:ns.length)).map{m in
            let kind=ns.substring(with:m.range(at:1)); let indent=kind == "subsection" ? "  " : kind == "subsubsection" ? "    " : ""
            return (indent+ns.substring(with:m.range(at:2)),ns.substring(to:m.range.location).filter{$0 == "\n"}.count+1)
        }; outlineTable.reloadData()
    }
    @discardableResult func saveCurrent(interactive:Bool=true)->Bool {
        saveTimer?.invalidate()
        guard dirty,let current=current else{return true}
        guard projectFolderAnswers("Not saved yet") else {
            // Try again shortly; the edits stay in the editor meanwhile.
            saveTimer=Timer.scheduledTimer(withTimeInterval:Tuning.Projects.externalChangeCheckInterval,repeats:false){[weak self] _ in
                guard let self,self.saveCurrent() else{return}
                if self.auto.state == .on {self.requestBuild()}
            }
            return false
        }
        do {
            let disk=try String(contentsOf:current,encoding:.utf8)
            if disk != loadedText {
                guard interactive else{return false}
                let a=NSAlert(); a.messageText="This file changed outside Bivio"
                a.informativeText="Reload the disk version, keep your edits in a separate file, or cancel. Bivio will not overwrite the external changes."
                a.addButton(withTitle:"Reload Disk Version"); a.addButton(withTitle:"Save My Edits As…"); a.addButton(withTitle:"Cancel")
                let choice=a.runModal()
                if choice == .alertFirstButtonReturn {loadedText=disk; dirty=false; setEditor(disk); window.isDocumentEdited=false; return true}
                if choice == .alertSecondButtonReturn {
                    let panel=NSSavePanel(); panel.nameFieldStringValue=current.deletingPathExtension().lastPathComponent+"-my-edits."+current.pathExtension
                    if panel.runModal() == .OK,let u=panel.url {try editor.string.write(to:u,atomically:true,encoding:.utf8)}
                }
                return false
            }
            // Preserve one recoverable previous version per edited file.
            if let project=project {
                let backup=project.appendingPathComponent(".bivio/backups").appendingPathComponent(relative(current))
                try fm.createDirectory(at:backup.deletingLastPathComponent(),withIntermediateDirectories:true)
                try disk.write(to:backup,atomically:true,encoding:.utf8)
            }
            try editor.string.write(to:current,atomically:true,encoding:.utf8)
            loadedText=editor.string; dirty=false; window.isDocumentEdited=false
            fileTitle.stringValue=relative(current); status.stringValue="Saved • \(current.lastPathComponent)"
            if let project=project {fingerprints=snapshot(project)}
            return true
        } catch {if interactive {alert("Could not save your changes",error.localizedDescription)};return false}
    }
    func storeManifest() {
        guard let url=projectManifest,let main=main else{return}
        do {try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            var settings=["main":relative(main)]
            settings["engine"]=engine.rawValue
            try JSONSerialization.data(withJSONObject:settings,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:.atomic)
        } catch {status.stringValue="Could not save project settings: \(error.localizedDescription)"}
    }
    /// Checks the project for changes made outside Bivio (every Tuning.Projects.externalChangeCheckInterval).
    /// The folder is read on WorkQueues.files, one check at a time, so a folder that stops answering
    /// holds that queue, not the main thread; checks simply pause until it answers again.
    func pollFiles() {
        guard let project=project,!pollInFlight else{return}
        pollInFlight=true
        let open=current,unsaved=dirty,token=session,sourceRevision=revision
        WorkQueues.files.async { [weak self] in
            guard let self else{return}
            let now=self.snapshot(project)
            let disk=unsaved ? nil : open.flatMap{try? String(contentsOf:$0,encoding:.utf8)}
            let listed=self.sourceFiles(project)
            // Back on the main thread through its run loop (common modes), so the result also lands
            // while a menu, a modal panel or another main-queue task is running.
            let main=CFRunLoopGetMain()
            CFRunLoopPerformBlock(main,CFRunLoopMode.commonModes.rawValue) {
                self.pollInFlight=false
                guard self.session == token else{return}
                if self.folderStalled {self.folderStalled=false;self.status.stringValue="\(project.lastPathComponent) is answering again"}
                // An edit made (and perhaps saved) since this read began is newer than what was read:
                // the result must not replace it or roll back the fingerprints. The next check reads again.
                guard self.revision == sourceRevision,now != self.fingerprints else{return}
                self.fingerprints=now
                if let open,self.current == open,!self.dirty,let disk,disk != self.loadedText {
                    let selection=self.editor.selectedRange(); self.loadedText=disk; self.setEditor(disk)
                    self.editor.setSelectedRange(NSRange(location:min(selection.location,(disk as NSString).length),length:0)); self.updateOutline()
                }
                self.files=listed;self.refreshSidebar()
                self.revision += 1
                if self.auto.state == .on {self.requestBuild()}
            }
            CFRunLoopWakeUp(main)
        }
    }
    func requestBuild() {
        guard saveCurrent(),let main=main,let project=project else{return}
        if isBuilding || isInstalling {buildAgain=true; return}
        guard projectFolderAnswers("Not compiled yet") else{return}
        let builds:URL
        do {builds=try projectBuildsFolder(in:project)} catch {status.stringValue=error.localizedDescription;return}
        isBuilding=true; buildAgain=false; let token=session; let buildRevision=revision
        packageBrowser?.updateStatus()   // Install and Uninstall wait while a build runs
        compileMenuItem.isEnabled=false;stopMenuItem.isEnabled=true;progress.startAnimation(nil)
        status.stringValue="Compiling \(relative(main))…"
        let output=builds.appendingPathComponent(UUID().uuidString)
        let allowDownloads=downloadNextBuild; downloadNextBuild=false
        let installing=missingPackages.filter{$0.available}.map{$0.name}
        if allowDownloads {status.stringValue="Installing \(installing.joined(separator:", "))…"}
        installButton.isEnabled=false
        let builder=compiler!,inventory=packages!,projectFiles=files,texEngine=engine,catalog=catalog;builder.prepareForBuild()
        // The last successful build of this project (kept by cleanupBuilds): its .aux files let
        // an unchanged document finish in one TeX pass. Only a folder in this project's builds.
        let previous=lastGoodPDF.map{$0.deletingLastPathComponent()}.flatMap{Sandbox.real($0.deletingLastPathComponent()) == Sandbox.real(builds) ? $0 : nil}
        WorkQueues.build.async { [weak self] in
            let before=allowDownloads ? inventory.installedFiles() : []
            let interval=signposts.beginInterval("Compile",id:signposts.makeSignpostID())
            let result=builder.build(main:main,output:output,allowDownloads:allowDownloads,engine:texEngine,project:project,previous:previous)
            signposts.endInterval("Compile",interval)
            let added=allowDownloads ? inventory.installedFiles().subtracting(before) : []
            // Only a failed build can be missing something; a successful one loaded everything it asked for.
            let missing=result.success || result.cancelled ? [] : inventory.missing(projectFiles:projectFiles,log:result.log,fromLogOnly:texEngine != .builtin,onCTAN:{catalog?.owner(of:$0) != nil})
            DispatchQueue.main.async {
                guard let self=self else{return}
                self.isBuilding=false;self.compileMenuItem.isEnabled=true
                self.packageBrowser?.updateStatus()
                self.stopMenuItem.isEnabled=false;self.progress.stopAnimation(nil)
                if !added.isEmpty,let catalog=self.catalog {self.ledger.record(newFiles:added,catalog:catalog)}
                if token == self.session {
                    if !result.cancelled {self.missingPackages=missing}
                    self.updateInstallBar()
                    self.agentBuildGeneration += 1;self.lastBuildResult=result; self.issueList=result.issues; self.savedLog=result.log
                    self.renderLog(); self.updateFailureStrip()
                    if result.success,let u=result.pdf,self.viewingFile != nil {
                        // A project file is on show: keep it there; Back to Document PDF shows this build.
                        self.lastGoodPDF=u;self.lastCompiledRevision=buildRevision;self.exportMenuItem.isEnabled=true
                        self.status.stringValue="PDF updated • Click Back to Document PDF to see it"
                        self.logMenuItem.toolTip=result.issues.isEmpty ? "Build Log" : "Warnings (\(result.issues.count))"
                    } else if result.success,let u=result.pdf,let document=PDFDocument(url:u) {
                        let oldPage=self.pdf.currentPage.flatMap{self.pdf.document?.index(for:$0)} ?? 0
                        let oldScale=self.pdf.scaleFactor
                        let oldPoint=self.pdf.currentDestination?.point
                        signposts.emitEvent("PDF shown")
                        self.pdf.document=document
                        if let page=document.page(at:min(oldPage,max(0,document.pageCount-1))) {
                            if let point=oldPoint {self.pdf.go(to:PDFDestination(page:page,at:point))} else {self.pdf.go(to:page)}
                        }
                        if self.zoomFit {self.pdf.autoScales=true} else {self.pdf.autoScales=false; self.pdf.scaleFactor=oldScale}
                        self.lastGoodPDF=u;self.lastCompiledRevision=buildRevision;self.exportMenuItem.isEnabled=true; self.updatePage()
                        self.status.stringValue=allowDownloads ? "Installed \(installing.joined(separator:", ")) • PDF updated" : String(format:"PDF updated • %.2f s",result.seconds)
                        self.logMenuItem.toolTip=result.issues.isEmpty ? "Build Log" : "Warnings (\(result.issues.count))"
                    } else if result.cancelled {
                        self.status.stringValue="Compilation stopped • Last successful PDF kept"
                        self.logMenuItem.toolTip="Build Log"
                        self.pendingForward=nil
                        if self.pendingExport {self.pendingExport=false;self.status.stringValue="PDF not exported — compilation stopped"}
                    } else if !missing.isEmpty {
                        self.status.stringValue=allowDownloads ? "Could not install every package • Check your internet connection" : "Packages needed • Click Install to download them"
                        self.logMenuItem.toolTip="Build Errors"
                        self.pendingForward=nil
                        if self.pendingExport {self.pendingExport=false;self.status.stringValue="PDF not exported — install the missing packages first"}
                    } else {
                        self.status.stringValue=self.lastGoodPDF == nil ? "Build failed • No PDF produced" : "Build failed • Last successful PDF kept"
                        // The failure strip says why; the build log opens only when asked (Details).
                        self.logMenuItem.toolTip="Build Errors"
                        self.pendingForward=nil
                        if self.pendingExport {self.pendingExport=false;self.status.stringValue="PDF not exported — fix the build errors first"}
                    }
                    if result.success && self.pendingExport && self.lastCompiledRevision == self.revision && !self.dirty {
                        self.pendingExport=false;self.writeExport()
                    }
                    if result.success && self.lastCompiledRevision == self.revision && !self.dirty,
                       let pending=self.pendingForward {
                        self.pendingForward=nil;self.performForward(file:pending.0,index:pending.1)
                    }
                    self.cleanupBuilds()
                }
                // After Stop, only edits made since the stop (buildAgain) restart compilation.
                let repeatBuild=self.buildAgain || (!result.cancelled && token == self.session && buildRevision != self.revision && (self.auto.state == .on || self.pendingExport || self.pendingForward != nil))
                self.buildAgain=false
                if repeatBuild {self.requestBuild()}
            }
        }
    }
    func cleanupBuilds() {
        guard let project=project,let builds=try? projectBuildsFolder(in:project),let all=try? fm.contentsOfDirectory(at:builds,includingPropertiesForKeys:[.creationDateKey]) else{return}
        let sorted=all.sorted{((try? $0.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast)}
        for folder in sorted.dropFirst(Tuning.Projects.keptBuilds) where folder != lastGoodPDF?.deletingLastPathComponent() {try? fm.removeItem(at:folder)}
    }
    func renderLog() {
        let text=NSMutableAttributedString(string:"")
        if let result=lastBuildResult {
            let feedback=result.explanation
            text.append(NSAttributedString(string:feedback.summary+"\n",attributes:[.font:NSFont.systemFont(ofSize:13,weight:.semibold),.foregroundColor:NSColor.labelColor]))
            if !feedback.suggestion.isEmpty {text.append(NSAttributedString(string:feedback.suggestion+"\n\n",attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.labelColor]))}
        }
        for (i,issue) in issueList.enumerated() {
            let location=issue.file.isEmpty ? "" : "\(issue.file):\(issue.line)  "
            var attributes:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedSystemFont(ofSize:11,weight:.medium),.foregroundColor:NSColor.labelColor]
            if diagnosticSource(issue) != nil {attributes[.link]="issue:\(i)"}
            text.append(NSAttributedString(string:"\(issue.severity == .warning ? "Warning" : "Error"): \(location)\(issue.message)\n",attributes:attributes))
        }
        text.append(NSAttributedString(string:"\n──────── Full build log ────────\n\n"+savedLog,
            attributes:[.font:NSFont.monospacedSystemFont(ofSize:11,weight:.regular),.foregroundColor:NSColor.labelColor]))
        logText.textStorage?.setAttributedString(text)
    }
    func textView(_ textView:NSTextView,clickedOnLink link:Any,at charIndex:Int)->Bool {
        let str=String(describing:link)
        guard textView === logText,str.hasPrefix("issue:"),let i=Int(str.dropFirst(6)),i>=0,i<issueList.count else{return false}
        let issue=issueList[i]
        guard let url=diagnosticSource(issue) else{return false}
        selectFile(url);if current == url {goLine(issue.line)}
        return true
    }
    func diagnosticSource(_ issue:BuildIssue)->URL? {
        guard issue.line>0,!issue.file.isEmpty,let main=main else{return nil}
        var url=issue.file.hasPrefix("/") ? URL(fileURLWithPath:issue.file) : main.deletingLastPathComponent().appendingPathComponent(issue.file)
        if url.pathExtension.isEmpty {url=url.appendingPathExtension("tex")}
        guard ["tex","sty","cls","ltx","bib","def","cfg"].contains(url.pathExtension.lowercased()) else{return nil}
        return try? agentProjectFile(url.path)
    }
    func goLine(_ line:Int) {
        let ns=editor.string as NSString; var location=0
        if line>1 {for _ in 1..<line {if location>=ns.length {break};location=NSMaxRange(ns.lineRange(for:NSRange(location:location,length:0)))}}
        let range=ns.lineRange(for:NSRange(location:min(location,ns.length),length:0))
        editor.setSelectedRange(range);editor.scrollRangeToVisible(range);window.makeFirstResponder(editor)
    }
    func updatePage() {
        pageIndicator?.isHidden = !prefs.bool(forKey:"showPageNumber") || pdf.document == nil
        guard let document=pdf.document else {pageLabel.stringValue="No PDF yet";return}
        let index=pdf.currentPage.map{document.index(for:$0)+1} ?? 1
        pageLabel.stringValue="\(index) / \(document.pageCount)"
    }
    func windowDidChangeScreen(_ notification:Notification) {
        window.contentView?.needsLayout=true;lineRuler?.needsDisplay=true
        if zoomFit {pdf.autoScales=true}
    }
    func windowDidChangeBackingProperties(_ notification:Notification) {
        lineRuler?.needsDisplay=true;editor.needsDisplay=true
        if zoomFit {pdf.autoScales=true}
    }
    @objc func openPanel() {
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=true;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[UTType(filenameExtension:"tex") ?? .plainText]
        panel.message="Choose a project folder or its main .tex file."
        if panel.runModal() == .OK,let u=panel.url {openProject(u)}
    }
    @objc func newProject() {
        guard saveCurrent() else{return}
        let panel=NSSavePanel();panel.title="New LaTeX Project";panel.nameFieldStringValue="Untitled Project"
        panel.message="Choose where to create a project folder."
        if panel.runModal() == .OK,let url=panel.url {
            do {
                guard !fm.fileExists(atPath:url.path) else{alert("Folder already exists","Choose a new folder name or open the existing project.");return}
                try fm.createDirectory(at:url,withIntermediateDirectories:true)
                try Self.starter.write(to:url.appendingPathComponent("main.tex"),atomically:true,encoding:.utf8)
                openProject(url)
            } catch {alert("Could not create project",error.localizedDescription)}
        }
    }
    @objc func newFile() {beginProjectCreation(folder:false)}
    @objc func newFolder() {beginProjectCreation(folder:true)}
    @objc func saveAction() {let changed=dirty;if saveCurrent(),changed,auto.state == .on{requestBuild()}}
    @objc func compileAction() {requestBuild()}
    @objc func cancelBuild() {guard isBuilding else{return};buildAgain=false;compiler.cancel();status.stringValue="Stopping compilation…"}
    @objc func toggleAutoCompile() {auto.state = auto.state == .on ? .off : .on;autoChanged()}
    @objc func autoChanged() {prefs.set(auto.state == .on,forKey:"auto");if auto.state == .on{requestBuild()}}
    @objc func exportPDF() {
        guard main != nil,saveCurrent() else{return}
        // Export must include the latest edit, even when Auto is off or a build is active.
        if lastGoodPDF == nil || isBuilding || lastCompiledRevision != revision {
            pendingExport=true;requestBuild();return
        }
        writeExport()
    }
    func exportPDFFile() throws->URL {
        guard let source=lastGoodPDF,let main=main else{throw AgentError("NO_PDF","Compile a document first")}
        let target=main.deletingPathExtension().appendingPathExtension("pdf")
        try Data(contentsOf:source).write(to:target,options:.atomic)
        exportedPDF=target;refreshFiles()
        status.stringValue="Exported \(target.lastPathComponent) → \(target.deletingLastPathComponent().path)";status.toolTip=target.path
        if let project=project {fingerprints=snapshot(project)}
        return target
    }
    func writeExport() {
        do {_ = try exportPDFFile()} catch {alert("Could not export PDF",error.localizedDescription)}
    }
    @objc func revealExport() {
        let target=exportedPDF ?? main?.deletingPathExtension().appendingPathExtension("pdf")
        if let target=target,fm.fileExists(atPath:target.path) {NSWorkspace.shared.activateFileViewerSelecting([target])}
    }
    func setLogVisible(_ visible:Bool) {
        logMenuItem.state=visible ? .on : .off
        logVisible=visible;logBox.isHidden = !visible;failureStrip?.setDetailsShown(visible)
        logHeight.constant=visible ? 200 : 0
        window.contentView?.layoutSubtreeIfNeeded()
    }
    @objc func togglePageNumber() {prefs.set(!prefs.bool(forKey:"showPageNumber"),forKey:"showPageNumber");pageNumberMenuItem.state=prefs.bool(forKey:"showPageNumber") ? .on : .off;updatePage()}
    @objc func toggleLog() {setLogVisible(!logVisible)}
    @objc func zoomIn(){zoomFit=false;pdf.autoScales=false;pdf.zoomIn(nil)}
    @objc func zoomOut(){zoomFit=false;pdf.autoScales=false;pdf.zoomOut(nil)}
    /// Fit PDF to Window. Turning automatic scaling off and on again makes PDFKit refit even when it
    /// believes it is already fitting; setting it to true alone does nothing in that case.
    @objc func fitPDF(){zoomFit=true;pdf.autoScales=false;pdf.autoScales=true}
    @objc func revealProject(){if let project=project{NSWorkspace.shared.activateFileViewerSelecting([project])}}
    func openExample(_ name:String) {
        guard saveCurrent() else{return}
        let dest=support.appendingPathComponent("Projects/\(name)")
        do {
            if !fm.fileExists(atPath:dest.path) {
                try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                try fm.copyItem(at:Bundle.main.resourceURL!.appendingPathComponent("Examples/\(name)"),to:dest)
            }
            openProject(dest)
        } catch {alert("Could not open example",error.localizedDescription)}
    }
    @objc func welcomeExample(){openExample("Welcome")}
    @objc func sampleReportExample(){openExample("Sample Report")}
    @objc func showHelp(){alert("Bivio Quick Start",AppController.quickStartText)}
    /// Help → Show Diagnostic Reports: the folder the hang watchdog writes to, in Finder.
    @objc func showDiagnosticReports(){
        try? fm.createDirectory(at:diagnosticsFolder,withIntermediateDirectories:true)
        NSWorkspace.shared.open(diagnosticsFolder)
    }
    /// Help → Save Diagnostic Report Now. Recording call stacks takes a few seconds, so it runs on a
    /// thread of its own (not a dispatch worker, which may be the very thing that is short).
    @objc func saveDiagnosticReport(){
        let diagnostics=hangDiagnostics ?? HangDiagnostics(folder:diagnosticsFolder)
        status.stringValue="Saving a diagnostic report…"
        Thread.detachNewThread {
            let url=diagnostics.capture(reason:"Requested from the Help menu")
            DispatchQueue.main.async {[weak self] in
                self?.status.stringValue=url == nil ? "Could not save a diagnostic report" : "Diagnostic report saved"
                if let url {NSWorkspace.shared.activateFileViewerSelecting([url])}
            }
        }
    }
    /// Help → Quick Start. Quotes current values from Tuning, so it never goes out of date.
    static var quickStartText:String {"Open a folder or .tex file. Edits save locally after \(Tuning.Editing.autosaveDelay) seconds; Build → Auto Compile rebuilds the PDF. ⌘Enter recompiles, ⌘S saves, ⌘F searches, and ⌘E exports the PDF. Double click a source word to find it in the PDF; triple click the PDF to open the corresponding source. ⌘J shows the cursor in the PDF; ⇧⌘J shows the PDF selection in the source. SyncTeX maps typeset locations; macros, equations and generated text may resolve to the containing source line. Right click a TeX file to set the main document, marked with a star in Files. Insert adds common LaTeX structures. ⌘3 opens Symbols: sketch a symbol, choose a match, then copy or insert its LaTeX command. When a build fails, a strip above the PDF says why, with a link to the line; Details there (or View → Build Log) shows the compiler's full output. Packages are never downloaded on their own: when a document needs one that isn't installed, click Install in the bar above the PDF.\n\nFile → Open Sample Report opens an editable copy of a short example report. The bundled original is unchanged. A previous file version is kept in .bivio/backups inside each project."}
    @objc func about(){
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        alert("Bivio", "Version \(version)\nNative LaTeX editor, local compilation and PDF preview.\n\nSymbols: Detexify catalog and previews (MIT), with handwriting data from Detexify contributors (ODbL 1.0). Licenses and attribution are included in the app bundle.")
    }
    @objc func quit(){NSApp.terminate(nil)}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if handOverTo != nil {return .terminateNow}   // handed over: nothing was opened here
        // Unsaved edits and a folder that won't answer: ask rather than hang trying to save.
        if dirty,current != nil,let project,!folderProbe.responds(project) {
            guard confirmQuitWithoutSaving?() ?? askQuitWithoutSaving(project) else{return .terminateCancel}
            compiler?.cancel();return stopPDFImportBeforeTermination()
        }
        guard saveCurrent() else{return .terminateCancel};compiler?.cancel();return stopPDFImportBeforeTermination()
    }
    func askQuitWithoutSaving(_ project:URL)->Bool {
        let alert=NSAlert()
        alert.messageText="Quit without saving your latest edits?"
        alert.informativeText="The folder \(project.lastPathComponent) isn't answering (iCloud Drive or its disk may be stalled), so Bivio can't save there now. Keep Bivio open and it will save as soon as the folder answers, or copy your text somewhere else first."
        alert.addButton(withTitle:"Keep Bivio Open");alert.addButton(withTitle:"Quit Without Saving")
        return alert.runModal() == .alertSecondButtonReturn
    }
    /// Closing the window quits; applicationShouldTerminate saves first, or asks if it can't.
    func windowShouldClose(_ sender:NSWindow)->Bool {NSApp.terminate(nil);return false}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        guard handOverTo == nil,let window else{return false}
        window.makeKeyAndOrderFront(nil);return true
    }
    func application(_ sender:NSApplication,openFile filename:String)->Bool {
        if handOverTo != nil {handOverFiles.append(URL(fileURLWithPath:filename));return true}   // the other Bivio opens it
        // Under a test run, AppKit offers the results folder from the command line as a file to open.
        guard AppController.testRoot == nil else {return false}
        openProject(URL(fileURLWithPath:filename));return true
    }
    func alert(_ title:String,_ message:String){let a=NSAlert();a.messageText=title;a.informativeText=message;a.addButton(withTitle:"OK");a.runModal()}
    static let starter = #"""
    \documentclass[11pt]{article}
    \usepackage[margin=1in]{geometry}
    \usepackage{amsmath,amssymb,graphicx}
    \title{Untitled Document}
    \author{}
    \date{}
    \begin{document}
    \maketitle
    \section{Introduction}
    Write your document here.
    \end{document}
    """#
}
