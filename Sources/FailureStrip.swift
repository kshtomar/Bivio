import AppKit

/// The strip above the PDF that says why the last build failed (see BuildReason): what is wrong,
/// a link to the line, and what to try. It appears when a build fails and stays until a build
/// succeeds, so a document that stopped compiling can't go unnoticed while you type. Details opens
/// the build log, which keeps the compiler's full output for anyone who wants to read it.
/// Its color is a setting (Settings → Compilation); the text turns black or white to stay readable.
final class BuildFailureStrip: NSView {
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let locationButton = StripButton(link: true)
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    let detailsButton = StripButton(link: false)
    private(set) var reason: BuildReason?
    var color: NSColor = BuildFailureStrip.defaultColor { didSet { applyColors() } }
    static let defaultColor = NSColor.black

    init(target: AnyObject, location: Selector, details: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 52))
        wantsLayer = true
        icon.image = NSImage(systemSymbolName: "exclamationmark.octagon.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        locationButton.target = target; locationButton.action = location
        locationButton.setContentCompressionResistancePriority(.init(700), for: .horizontal)
        detailsButton.target = target; detailsButton.action = details
        detailsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailsButton.toolTip = "The compiler's full output (View → Build Log)"
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.maximumNumberOfLines = 2
        hintLabel.cell?.truncatesLastVisibleLine = true
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let row = stack([icon, titleLabel, locationButton, flexibleSpace(), detailsButton], spacing: 8)
        for view in [row, hintLabel] as [NSView] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            hintLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            hintLabel.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 2),
            hintLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Build failed")
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows a failure. location: "main.tex, line 3", or nil when the compiler gave none; linked: a
    /// click on it opens that line (the file is in the project).
    func show(_ reason: BuildReason, location: String?, linked: Bool) {
        self.reason = reason
        titleLabel.stringValue = reason.title
        titleLabel.toolTip = reason.title
        locationButton.isHidden = location == nil
        locationButton.isEnabled = linked
        locationButton.text = location ?? ""
        locationButton.toolTip = linked ? "Show \(reason.file), line \(reason.line)" : reason.file
        locationButton.setAccessibilityLabel(location.map { linked ? "Go to \($0)" : $0 })
        let more = reason.moreErrors == 0 ? "" : " \(reason.moreErrors) more error\(reason.moreErrors == 1 ? "" : "s") in Details."
        hintLabel.stringValue = reason.hint + more
        setAccessibilityValue("\(reason.title). \(location.map { $0 + ". " } ?? "")\(reason.hint)\(more)")
        applyColors()
    }
    func setDetailsShown(_ shown: Bool) { detailsButton.text = shown ? "Hide Details" : "Details" }

    /// Black text on a light strip, white on a dark one: whichever contrasts more with the color.
    var textColor: NSColor { BuildFailureStrip.luminance(color) > 0.179 ? .black : .white }
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }
    private func applyColors() {
        let text = textColor
        layer?.backgroundColor = (color.usingColorSpace(.sRGB) ?? color).cgColor
        icon.contentTintColor = text
        titleLabel.textColor = text
        hintLabel.textColor = text.withAlphaComponent(0.8)
        locationButton.tint = text; detailsButton.tint = text
    }
    override func layout() {
        super.layout()
        // A wrapping label needs its width to know its height.
        if abs(hintLabel.preferredMaxLayoutWidth - hintLabel.frame.width) > 0.5 {
            hintLabel.preferredMaxLayoutWidth = hintLabel.frame.width; needsLayout = true
        }
    }
}

/// A button drawn in the strip's own text color: an underlined link, or a small filled button.
final class StripButton: NSButton {
    let link: Bool
    var tint: NSColor = .white { didSet { restyle() } }
    var text = "" { didSet { restyle() } }
    init(link: Bool) {
        self.link = link
        super.init(frame: .zero)
        isBordered = false; wantsLayer = true; layer?.cornerRadius = 5
        setButtonType(.momentaryPushIn)
        if !link { text = "Details" }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func restyle() {
        let font: NSFont = link ? .systemFont(ofSize: 11) : .systemFont(ofSize: 11, weight: .medium)
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint.withAlphaComponent(link ? 0.85 : 1)]
        if link && isEnabled { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        attributedTitle = NSAttributedString(string: text, attributes: attributes)
        layer?.backgroundColor = link ? nil : tint.withAlphaComponent(0.16).cgColor
        invalidateIntrinsicContentSize()
    }
    override var isEnabled: Bool { didSet { restyle() } }
    override var intrinsicContentSize: NSSize {
        let size = attributedTitle.size()
        return link ? NSSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2) : NSSize(width: ceil(size.width) + 18, height: ceil(size.height) + 7)
    }
    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
}

extension AppController {
    static let failureStripColorKey = "failureStripColor"
    /// The strip's color: Settings → Compilation, kept as sRGB hex ("#000000"). Black by default.
    var failureStripColor: NSColor {
        get { prefs.string(forKey: Self.failureStripColorKey).flatMap(Self.color(hex:)) ?? BuildFailureStrip.defaultColor }
        set {
            if let hex = Self.hex(newValue), hex != Self.hex(BuildFailureStrip.defaultColor) { prefs.set(hex, forKey: Self.failureStripColorKey) }
            else { prefs.removeObject(forKey: Self.failureStripColorKey) }
            failureStrip?.color = failureStripColor
            failureStripWell?.color = failureStripColor
        }
    }
    static func hex(_ color: NSColor) -> String? {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
    static func color(hex: String) -> NSColor? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    func makeFailureStrip() -> BuildFailureStrip {
        let strip = BuildFailureStrip(target: self, location: #selector(goToFailure), details: #selector(toggleLog))
        strip.color = failureStripColor
        strip.isHidden = true
        failureStrip = strip
        return strip
    }
    /// Shows the last build's failure, or hides the strip: after a success, a stop, before any
    /// build, and while the Install bar explains the failure (packages that aren't installed).
    func updateFailureStrip() {
        guard let strip = failureStrip else { return }
        guard let result = lastBuildResult, missingPackages.isEmpty, let reason = result.reason else {
            if !strip.isHidden { strip.isHidden = true; window?.contentView?.layoutSubtreeIfNeeded() }
            return
        }
        let location = reason.line > 0 ? "\((reason.file as NSString).lastPathComponent), line \(reason.line)" : nil
        strip.show(reason, location: location, linked: failureSource != nil)
        strip.setDetailsShown(logVisible)
        if strip.isHidden { strip.isHidden = false; window?.contentView?.layoutSubtreeIfNeeded() }
    }
    /// The project file and line of the last failure, when the compiler named one in the project.
    var failureSource: (URL, Int)? {
        guard let reason = lastBuildResult?.reason, reason.line > 0,
              let url = diagnosticSource(BuildIssue(file: reason.file, line: reason.line, message: "")) else { return nil }
        return (url, reason.line)
    }
    /// The strip's location link: opens the file and selects the line.
    @objc func goToFailure() {
        guard let (url, line) = failureSource else { return }
        selectFile(url); if current == url { goLine(line) }
    }

    /// Settings → Compilation: the strip's color, and a button back to black.
    func failureStripSettings() -> NSView {
        let well = NSColorWell(style: .default)
        well.color = failureStripColor; well.target = self; well.action = #selector(failureStripColorChosen(_:))
        well.setAccessibilityLabel("Failure strip color")
        NSLayoutConstraint.activate([well.widthAnchor.constraint(equalToConstant: 44), well.heightAnchor.constraint(equalToConstant: 24)])
        failureStripWell = well
        let reset = button("Use Black", self, #selector(resetFailureStripColor))
        let note = NSTextField(wrappingLabelWithString: "The strip above the PDF that says why a build failed. It stays until a build succeeds.")
        note.font = .systemFont(ofSize: 12); note.textColor = .secondaryLabelColor
        note.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return stack([stack([label("Failure strip color", size: 13), well, reset], spacing: 12), note], vertical: true, spacing: 6)
    }
    @objc func failureStripColorChosen(_ sender: NSColorWell) { failureStripColor = sender.color }
    @objc func resetFailureStripColor() { failureStripColor = BuildFailureStrip.defaultColor }
}
