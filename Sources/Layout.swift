import AppKit

// Pin cross-axis edges explicitly. NSStackView.alignment is alignment,
// not a fill mode; using .width can leave contents narrow or misplaced.
func fillColumn(_ children:[NSView]) -> NSView {
    let host=NSView()
    var previous:NSView?
    for view in children {
        host.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo:host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo:host.trailingAnchor),
            view.topAnchor.constraint(equalTo:previous?.bottomAnchor ?? host.topAnchor)
        ])
        previous=view
    }
    previous?.bottomAnchor.constraint(equalTo:host.bottomAnchor).isActive=true
    return host
}
func flexibleSpace() -> NSView {
    let view=NSView()
    view.setContentHuggingPriority(.init(1),for:.horizontal)
    view.setContentCompressionResistancePriority(.init(1),for:.horizontal)
    return view
}
final class EditorSplitController:NSSplitViewController {
    init(sidebar:NSView,editor:NSView,preview:NSView) {
        super.init(nibName:nil,bundle:nil)
        splitView.isVertical=true;splitView.dividerStyle = .thin
        let definitions:[(NSView,CGFloat,CGFloat)] = [(sidebar,210,340),(editor,300,10000),(preview,420,10000)]
        for (view,min,max) in definitions {
            let controller=NSViewController();controller.view=view
            let item=NSSplitViewItem(viewController:controller)
            item.minimumThickness=min;item.maximumThickness=max
            item.canCollapse=false;item.holdingPriority = .init(view === sidebar ? 260 : 250)
            addSplitViewItem(item)
        }
    }
    required init?(coder:NSCoder){fatalError()}
}

/// One option in the Editor/Packages bar: an icon centred in a square highlight. A plain view
/// rather than an NSButton, whose hidden padding made the highlight taller than wide.
final class ActivityTab: NSView {
    private let icon = NSImageView()
    private let action: () -> Void
    var contentTintColor: NSColor? { get { icon.contentTintColor } set { icon.contentTintColor = newValue } }
    var isSelected = false { didSet { layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor : NSColor.clear.cgColor } }
    init(symbol: String, name: String, tip: String, size: CGFloat = 38, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true; layer?.cornerRadius = 8
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        addSubview(icon); icon.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
                                     icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor)])
        toolTip = "\(name) — \(tip)"
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { action() }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    func performClick(_ sender: Any?) { action() }
}

/// A read-only preview overlay: pointer events continue to reach PDFKit beneath it.
final class PageIndicatorView:NSVisualEffectView {
    override func hitTest(_ point:NSPoint)->NSView? {nil}
}
