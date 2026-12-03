import AppKit

/// Browse, search and install LaTeX packages, shown inside the main window in place of the
/// editor and preview. Nothing is downloaded until Install is clicked.
final class PackageBrowserController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var app: AppController?
    let catalog: PackageCatalog
    let topics: [String]
    private(set) var results: [CatalogMatch] = []
    private var installed: Set<String> = []
    private var selected: CatalogMatch?
    /// The LaTeX package or class file the detail pane acts on, e.g. "longtable.sty".
    private(set) var selectedFile: String?

    let search = NSSearchField()
    let topicPopup = NSPopUpButton()
    let showPopup = NSPopUpButton()
    let countLabel = label("", size: 11)
    let table = NSTableView()

    let titleLabel = label("", size: 22, weight: .semibold)
    /// Green check beside the name when the package is installed.
    /// "Import command:" and the line to put in a document, e.g. \usepackage{booktabs}.
    let importLabel = label("Import command:", size: 12, weight: .semibold)
    let importCode = NSTextField(labelWithString: "")
    let titleCheck = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Installed")!)
    let partOfLabel = label("", size: 12)
    let captionLabel = NSTextField(wrappingLabelWithString: "")
    let statusIcon = NSImageView()
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    var installButton: NSButton!
    var uninstallButton: NSButton!
    var addButton: NSButton!
    var ctanButton: NSButton!
    let spinner = NSProgressIndicator()
    let loadLabel = label("Package to load:", size: 12)
    let loadPopup = NSPopUpButton()
    var loadRow: NSStackView!
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let infoGrid = NSGridView()
    let descriptionTitle = label("ABOUT", size: 11, weight: .semibold)
    /// Description with LaTeX commands as code and maths as code plus its compiled result.
    let descriptionText = AutoHeightTextView()
    private var renderer: SnippetRenderer?
    /// LaTeX fragments still being compiled for the package on show (tests wait on this).
    private(set) var pendingPreviews = 0
    let emptyLabel = label("Select a package to see what it does.", size: 13)
    var detailStack: NSStackView!
    var detailScroll: NSScrollView!
    private var split: NSSplitViewController!
    /// A title header, then the list and details side by side. The left bar switches between Editor and Packages.
    private(set) var view: NSView!

    init(app: AppController, catalog: PackageCatalog) {
        self.app = app
        self.catalog = catalog
        self.topics = catalog.commonTopics()
        super.init()
        split = makeSplit()
        let title = label("Packages", size: 14, weight: .semibold)
        let note = label("Search, read about and install LaTeX packages. Nothing downloads until you click Install.", size: 11)
        note.textColor = .secondaryLabelColor; note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = inset(stack([title, note, flexibleSpace()], spacing: 10), top: 9, side: 16, bottom: 9)
        header.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let root = column(header, split.view)
        root.wantsLayer = true; root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root
        reload()
    }

    /// Puts the cursor in the search field.
    func focus() { view.window?.makeFirstResponder(search) }

    // MARK: Layout

    private func makeSplit() -> NSSplitViewController {
        let split = NSSplitViewController()
        split.splitView.isVertical = true; split.splitView.dividerStyle = .thin
        for (view, min, max) in [(makeList(), 280.0, 460.0), (makeDetail(), 420.0, 10000.0)] {
            let controller = NSViewController(); controller.view = view
            let item = NSSplitViewItem(viewController: controller)
            item.minimumThickness = min; item.maximumThickness = max; item.canCollapse = false
            item.holdingPriority = .init(min == 280 ? 260 : 250)
            split.addSplitViewItem(item)
        }
        return split
    }

    private func makeList() -> NSView {
        search.placeholderString = "Search by name or by what it does"
        search.delegate = self; search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("Search packages")
        topicPopup.addItem(withTitle: "All topics")
        for topic in topics { topicPopup.addItem(withTitle: prettyTopic(topic)) }
        topicPopup.target = self; topicPopup.action = #selector(filtersChanged)
        showPopup.addItems(withTitles: ["All packages", "Installed", "Not installed"])
        showPopup.target = self; showPopup.action = #selector(filtersChanged)
        let filters = stack([topicPopup, showPopup], spacing: 6)
        let header = stack([search, filters], vertical: true, spacing: 8)
        search.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        let top = inset(header, top: 12, side: 12, bottom: 10)

        let packageColumn = NSTableColumn(identifier: .init("package")); packageColumn.resizingMask = .autoresizingMask
        table.addTableColumn(packageColumn); table.headerView = nil
        table.rowHeight = 44; table.usesAutomaticRowHeights = false
        table.dataSource = self; table.delegate = self
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Packages")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        table.style = .inset
        countLabel.textColor = .secondaryLabelColor
        let foot = inset(stack([countLabel]), top: 6, side: 12, bottom: 6)
        return column(top, scroll, footer: foot)
    }

    private func makeDetail() -> NSView {
        partOfLabel.textColor = .secondaryLabelColor
        captionLabel.font = .systemFont(ofSize: 14)
        statusLabel.font = .systemFont(ofSize: 12)
        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        installButton = button("Install", self, #selector(installPressed)); installButton.bezelColor = accent
        uninstallButton = button("Uninstall", self, #selector(uninstallPressed))
        addButton = button("Add to Document", self, #selector(addPressed))
        addButton.toolTip = "Insert \\usepackage{…} into the open document's preamble"
        ctanButton = button("View on CTAN", self, #selector(ctanPressed))
        ctanButton.toolTip = "Open this package's page on ctan.org in your browser"
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        loadPopup.target = self; loadPopup.action = #selector(loadChanged)
        loadPopup.toolTip = "This TeX Live package contains several LaTeX packages; pick the one to install or add"
        loadRow = stack([loadLabel, loadPopup], spacing: 6)
        messageLabel.font = .systemFont(ofSize: 12); messageLabel.textColor = .secondaryLabelColor
        infoGrid.columnSpacing = 12; infoGrid.rowSpacing = 6
        descriptionTitle.textColor = .secondaryLabelColor
        descriptionText.setAccessibilityLabel("Package description")
        emptyLabel.textColor = .secondaryLabelColor

        titleCheck.contentTintColor = .systemGreen
        titleCheck.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        titleCheck.setContentHuggingPriority(.required, for: .horizontal)
        let titleRow = stack([titleLabel, titleCheck], spacing: 8)
        let statusRow = stack([statusIcon, statusLabel], spacing: 6)
        importCode.font = .monospacedSystemFont(ofSize: 12, weight: .regular); importCode.isSelectable = true
        importCode.wantsLayer = true; importCode.layer?.cornerRadius = 4
        importCode.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        importCode.setAccessibilityLabel("Import command")
        let importRow = stack([importLabel, importCode], spacing: 8)
        let buttons = stack([installButton, uninstallButton, addButton, ctanButton, spinner], spacing: 8)
        detailStack = stack([emptyLabel, titleRow, partOfLabel, captionLabel, statusRow, loadRow, buttons, messageLabel,
                             NSBox.separator(), importRow, infoGrid, descriptionTitle, descriptionText], vertical: true, spacing: 10)
        detailStack.setCustomSpacing(2, after: titleRow)
        detailStack.setCustomSpacing(14, after: captionLabel)
        detailStack.setCustomSpacing(16, after: messageLabel)
        detailStack.setCustomSpacing(12, after: importRow)
        detailStack.setCustomSpacing(16, after: infoGrid)
        detailStack.setCustomSpacing(4, after: descriptionTitle)
        for view in [captionLabel, statusRow, messageLabel, detailStack.arrangedSubviews[8], infoGrid, descriptionText] as [NSView] {
            view.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        }

        let document = FlippedView(); document.translatesAutoresizingMaskIntoConstraints = false
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(detailStack)
        detailScroll = NSScrollView(); detailScroll.hasVerticalScroller = true; detailScroll.drawsBackground = false
        detailScroll.documentView = document
        let clip = detailScroll.contentView
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            detailStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            detailStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            detailStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            detailStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
        ])
        showDetail(nil)
        return detailScroll
    }

    // MARK: Data

    /// Re-reads what is installed, keeping the current search and selection.
    func refresh() {
        installed = app?.packages.installedFiles() ?? []
        let keep = selectedFile
        reload()
        if let keep { selectedFile = keep; updateStatus() }
    }

    @objc func filtersChanged() { reload() }
    func controlTextDidChange(_ obj: Notification) { reload() }

    func reload() {
        if installed.isEmpty { installed = app?.packages.installedFiles() ?? [] }
        let topic = topicPopup.indexOfSelectedItem > 0 ? topics[topicPopup.indexOfSelectedItem - 1] : nil
        var found = catalog.search(search.stringValue, topic: topic)
        if showPopup.indexOfSelectedItem > 0, let inventory = app?.packages {
            let wantInstalled = showPopup.indexOfSelectedItem == 1
            found = found.filter { match in
                guard let file = primaryFile(match) else { return false }
                return (inventory.status(of: file, installed: installed) == .installed) == wantInstalled
            }
        }
        let previous = selected.map { key($0) }
        results = found
        table.reloadData()
        countLabel.stringValue = "\(results.count.formatted()) of \(catalog.packages.count.formatted()) packages"
        if let previous, let row = results.firstIndex(where: { key($0) == previous }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if !results.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        } else {
            showDetail(nil)
        }
    }

    private func key(_ match: CatalogMatch) -> String { match.package.n + "/" + (match.file ?? "") }

    /// The file a row stands for: the matched package inside a bundle, else its main one.
    func primaryFile(_ match: CatalogMatch) -> String? {
        let p = match.package
        if let f = match.file { return p.styles.contains(f) ? f + ".sty" : f + ".cls" }
        if let s = p.mainStyle { return s + ".sty" }
        return p.classes.first.map { $0 + ".cls" }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: PackageRow.id, owner: self) as? PackageRow) ?? PackageRow()
        let match = results[row]
        let file = primaryFile(match)
        let status = file.flatMap { app?.packages.status(of: $0, installed: installed) }
        cell.configure(title: match.file ?? match.package.n,
                       bundle: match.file == nil ? nil : match.package.n,
                       caption: match.package.c,
                       installed: status == .installed,
                       unavailable: status == .notInCompiler)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        showDetail(row >= 0 && row < results.count ? results[row] : nil)
    }

    // MARK: Detail

    private func showDetail(_ match: CatalogMatch?) {
        selected = match
        let hasMatch = match != nil
        for view in detailStack.arrangedSubviews { view.isHidden = !hasMatch }
        emptyLabel.isHidden = hasMatch
        messageLabel.stringValue = ""; messageLabel.isHidden = true
        guard let match else { selectedFile = nil; return }
        let p = match.package
        selectedFile = primaryFile(match)
        titleLabel.stringValue = match.file ?? p.n
        partOfLabel.stringValue = match.file == nil ? "" : "Part of the \(p.n) bundle"
        partOfLabel.isHidden = match.file == nil
        captionLabel.attributedStringValue = describeAttributed(describePieces(p.c), images: [:], size: 14)

        loadPopup.removeAllItems()
        let choices = p.styles.isEmpty ? p.classes : p.styles
        loadPopup.addItems(withTitles: choices)
        if let file = selectedFile { loadPopup.selectItem(withTitle: (file as NSString).deletingPathExtension) }
        loadRow.isHidden = choices.count < 2
        loadLabel.stringValue = p.styles.isEmpty ? "Class:" : "Package to load:"

        // Removing a grid row leaves its views behind, so drop those too.
        while infoGrid.numberOfRows > 0 { infoGrid.removeRow(at: 0) }
        infoGrid.subviews.forEach { $0.removeFromSuperview() }
        func row(_ name: String, _ value: String) {
            guard !value.isEmpty else { return }
            let key = label(name, size: 12); key.textColor = .secondaryLabelColor
            let text = NSTextField(wrappingLabelWithString: value); text.font = .systemFont(ofSize: 12); text.isSelectable = true
            infoGrid.addRow(with: [key, text])
        }
        row("Version", p.v ?? "")
        row("License", p.l.map(prettyLicense) ?? "")
        row("Topics", p.visibleTopics.map(prettyTopic).joined(separator: ", "))
        row("Needs", p.dep.joined(separator: ", "))
        if p.styles.count > 1 { row("Contains", listed(p.styles)) }
        if !p.classes.isEmpty { row(p.classes.count == 1 ? "Class" : "Classes", listed(p.classes)) }
        if infoGrid.numberOfRows > 0 {
            infoGrid.column(at: 0).xPlacement = .trailing
            infoGrid.column(at: 0).width = 70
        }
        showDescription(p)
        updateStatus()
        detailScroll.contentView.scroll(to: .zero)
    }

    /// Shows the description at once, then adds compiled previews of its maths when ready.
    private func showDescription(_ p: CatalogPackage) {
        let pieces = describePieces(p.d.isEmpty ? p.c : p.d)
        let maths = Array(Set(pieces.compactMap(renderableSource)))
        if renderer == nil, let app {
            renderer = SnippetRenderer(compiler: Compiler(binary: app.compiler.binary, cache: app.compiler.cache),
                                       scratch: app.support.appendingPathComponent("Previews"))
        }
        descriptionText.show(describeAttributed(pieces, images: renderer?.cached(maths) ?? [:]))
        guard let renderer, !maths.isEmpty, renderer.needsWork(maths) else { return }
        pendingPreviews += 1
        let name = p.n
        renderer.render(maths) { [weak self] images in
            guard let self else { return }
            self.pendingPreviews -= 1
            if self.selected?.package.n == name { self.descriptionText.show(describeAttributed(pieces, images: images)) }
        }
    }

    private func listed(_ names: [String]) -> String {
        names.count <= 24 ? names.joined(separator: ", ") : names.prefix(24).joined(separator: ", ") + " and \(names.count - 24) more"
    }

    @objc func loadChanged() {
        guard let p = selected?.package, let title = loadPopup.titleOfSelectedItem else { return }
        selectedFile = p.styles.contains(title) ? title + ".sty" : title + ".cls"
        messageLabel.isHidden = true
        updateStatus()
    }

    func updateStatus() {
        guard let file = selectedFile, let app, let package = selected?.package else { return }
        let status = app.packages.status(of: file, installed: installed)
        let name = (file as NSString).deletingPathExtension
        let isClass = file.hasSuffix(".cls")
        let removable = status == .installed && app.ledger.contains(package.n)
        let busy = app.isInstalling || app.isBuilding
        let use = isClass ? "\\documentclass{\(name)}" : "\\usepackage{\(name)}"
        let symbol: String, tint: NSColor
        switch status {
        case .installed:
            // The check beside the name says it; the import command is shown below.
            symbol = ""; tint = .secondaryLabelColor
            statusLabel.stringValue = ""
        case .notInstalled:
            symbol = "arrow.down.circle"; tint = .secondaryLabelColor
            statusLabel.stringValue = "Not installed. Install downloads it and the files it needs; nothing downloads before you click."
        case .notInCompiler:
            symbol = "exclamationmark.triangle.fill"; tint = .systemOrange
            statusLabel.stringValue = "Not in Workbench's compiler. Its package set predates this package, so it can't be installed yet."
        }
        statusIcon.image = symbol.isEmpty ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusIcon.isHidden = symbol.isEmpty
        statusIcon.contentTintColor = tint
        titleCheck.isHidden = status != .installed
        statusLabel.superview?.isHidden = status == .installed
        importCode.stringValue = " \(use) "
        installButton.isHidden = status != .notInstalled
        installButton.isEnabled = !busy
        installButton.title = "Install \(name)"
        uninstallButton.isHidden = !removable
        uninstallButton.isEnabled = !busy
        uninstallButton.title = package.n == name ? "Uninstall" : "Uninstall \(package.n)"
        uninstallButton.toolTip = package.n == name ? nil : "\(name) is part of \(package.n); uninstalling removes the whole bundle you installed"
        addButton.isHidden = isClass
        addButton.isEnabled = status == .installed || status == .notInstalled
        addButton.title = "Add to Document"
    }

    // MARK: Actions

    @objc func installPressed() {
        guard let file = selectedFile, let app else { return }
        installButton.isEnabled = false; addButton.isEnabled = false
        installButton.title = "Installing…"; spinner.startAnimation(nil)
        showMessage("Downloading \((file as NSString).deletingPathExtension) and the files it needs…")
        app.installPackage(file: file) { [weak self] ok, message in
            guard let self else { return }
            self.spinner.stopAnimation(nil)
            self.installed = app.packages.installedFiles()
            self.updateStatus()
            self.table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<self.results.count), columnIndexes: IndexSet(integer: 0))
            self.showMessage(message)
        }
    }

    @objc func uninstallPressed() {
        guard let package = selected?.package, let app else { return }
        let message = app.uninstallPackage(package.n)
        installed = app.packages.installedFiles()
        updateStatus()
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<results.count), columnIndexes: IndexSet(integer: 0))
        showMessage(message)
    }

    @objc func addPressed() {
        guard let file = selectedFile, let app else { return }
        showMessage(app.addPackageToDocument((file as NSString).deletingPathExtension))
    }

    @objc func ctanPressed() {
        guard let p = selected?.package, let url = URL(string: "https://ctan.org/pkg/\(p.n)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func showMessage(_ text: String) { messageLabel.stringValue = text; messageLabel.isHidden = text.isEmpty }

}

/// Two-line list row: name (plus its bundle) and summary, with an installed mark.
final class PackageRow: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("PackageRow")
    let title = label("", size: 13, weight: .semibold)
    let bundle = label("", size: 11)
    let caption = label("", size: 11)
    let mark = NSImageView()
    init() {
        super.init(frame: .zero)
        identifier = PackageRow.id
        bundle.textColor = .secondaryLabelColor; caption.textColor = .secondaryLabelColor
        for field in [title, bundle, caption] { field.lineBreakMode = .byTruncatingTail; field.cell?.truncatesLastVisibleLine = true }
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        bundle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mark.setContentHuggingPriority(.required, for: .horizontal)
        let top = stack([title, bundle, flexibleSpace(), mark], spacing: 4)
        let body = stack([top, caption], vertical: true, spacing: 2)
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            body.centerYAnchor.constraint(equalTo: centerYAnchor),
            top.widthAnchor.constraint(equalTo: body.widthAnchor),
            caption.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Keep text readable on the selection highlight.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
            for field in [bundle, caption] { field.textColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor }
        }
    }
    func configure(title: String, bundle: String?, caption: String, installed: Bool, unavailable: Bool) {
        self.title.stringValue = title
        self.bundle.stringValue = bundle.map { "in \($0)" } ?? ""
        self.caption.stringValue = caption
        if installed {
            mark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Installed"); mark.contentTintColor = .systemGreen
        } else if unavailable {
            mark.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Not in Workbench's compiler"); mark.contentTintColor = .tertiaryLabelColor
        } else {
            mark.image = nil
        }
        setAccessibilityLabel([title, bundle.map { "in \($0)" }, caption, installed ? "installed" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

func prettyTopic(_ topic: String) -> String {
    let names = ["maths": "Maths", "pgf-tikz": "PGF/TikZ", "font-otf": "OpenType fonts", "font-type1": "Type 1 fonts",
                 "font-supp": "Font support", "macro-supp": "Macro support", "doc-templ": "Document templates",
                 "journalpub": "Journal publication", "luatex": "LuaTeX", "pstricks": "PSTricks", "font-t1enc": "T1-encoded fonts",
                 "class": "Document classes", "bibtex-sty": "BibTeX styles", "biblatex": "BibLaTeX", "xetex": "XeTeX"]
    if let name = names[topic] { return name }
    let words = topic.replacingOccurrences(of: "-", with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}

func prettyLicense(_ code: String) -> String {
    let names = ["lppl": "LaTeX Project Public License", "lppl1.3": "LPPL 1.3", "lppl1.3c": "LPPL 1.3c", "lppl1.2": "LPPL 1.2",
                 "gpl": "GPL", "gpl2": "GPL 2", "gpl3": "GPL 3", "mit": "MIT", "pd": "Public domain", "bsd": "BSD",
                 "ofl": "SIL Open Font License", "cc-by-sa-4": "CC BY-SA 4.0", "apache2": "Apache 2.0", "other-free": "Other free license"]
    return code.split(separator: " ").map { part -> String in
        let key = String(part)
        if let name = names[key] { return name }
        if key.hasPrefix("lppl") { return "LPPL " + key.dropFirst(4) }   // lppl1.3a → LPPL 1.3a
        return key
    }.joined(separator: ", ")
}
