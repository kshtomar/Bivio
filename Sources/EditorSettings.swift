import AppKit

struct EditorPreferences: Codable, Equatable {
    var fontName = "System Monospaced"
    var fontSize: Double = 13
    var scheme = "System"
    var lineHeight: Double = 1
    static let key = "editorAppearance"
    static func load(_ prefs:UserDefaults)->EditorPreferences {
        guard let data=prefs.data(forKey:key), var value=try? JSONDecoder().decode(Self.self,from:data) else {return Self()}
        value.fontSize=value.fontSize.isFinite ? min(Double(Tuning.Editing.fontSizes.upperBound),max(Double(Tuning.Editing.fontSizes.lowerBound),value.fontSize)) : Double(Tuning.Editing.defaultFontSize)
        value.lineHeight=[1,1.25,1.5,2].contains(value.lineHeight) ? value.lineHeight : 1
        if !schemes.contains(value.scheme) {value.scheme="System"}
        return value
    }
    static let schemes=["System","Light","Dark","Solarized Light","Solarized Dark"]
    var font:NSFont {NSFont(name:fontName,size:CGFloat(fontSize)) ?? .monospacedSystemFont(ofSize:CGFloat(fontSize),weight:.regular)}
    var appearance:NSAppearance? {
        switch scheme {case "Light","Solarized Light":return NSAppearance(named:.aqua)
        case "Dark","Solarized Dark":return NSAppearance(named:.darkAqua)
        default:return nil}
    }
    private func hex(_ value:UInt32)->NSColor {NSColor(srgbRed:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,blue:CGFloat(value&255)/255,alpha:1)}
    var background:NSColor {scheme == "Solarized Light" ? hex(0xfdf6e3) : scheme == "Solarized Dark" ? hex(0x002b36) : .textBackgroundColor}
    var foreground:NSColor {scheme == "Solarized Light" ? hex(0x586e75) : scheme == "Solarized Dark" ? hex(0x93a1a1) : .labelColor}
    var syntax:[NSColor] {scheme.hasPrefix("Solarized") ? [hex(0x268bd2),hex(0xcb4b16),hex(0xb58900),hex(0x657b83)] : [.systemBlue,.systemBrown,.systemPurple,.secondaryLabelColor]}
}

final class EditorSettingsController:NSObject {
    weak var app:AppController?
    let view=NSStackView()
    let fontPopup=NSPopUpButton(),sizePopup=NSPopUpButton(),schemePopup=NSPopUpButton(),spacingPopup=NSPopUpButton(),packageSizePopup=NSPopUpButton()
    let preview=LatexEditor(frame:NSRect(x:0,y:0,width:450,height:100))
    init(app:AppController) {
        self.app=app;super.init()
        view.orientation = .vertical;view.alignment = .leading;view.spacing=14
        view.addArrangedSubview(label("Editor",size:17,weight:.semibold))
        fontPopup.addItem(withTitle:"System Monospaced")
        let fonts=NSFontManager.shared.availableFonts.filter{NSFont(name:$0,size:13)?.isFixedPitch == true}.sorted()
        fontPopup.addItems(withTitles:fonts)
        sizePopup.addItems(withTitles:(Tuning.Editing.fontSizes).map{"\($0) pt"})
        schemePopup.addItems(withTitles:EditorPreferences.schemes)
        spacingPopup.addItems(withTitles:["1.0","1.25","1.5","2.0"])
        for (title,control) in [("Font",fontPopup),("Text size",sizePopup),("Color scheme",schemePopup),("Line spacing",spacingPopup)] {
            let caption=label(title,size:13);caption.widthAnchor.constraint(equalToConstant:110).isActive=true
            control.widthAnchor.constraint(equalToConstant:300).isActive=true
            control.target=self;control.action=#selector(changed);control.setAccessibilityLabel(title)
            view.addArrangedSubview(stack([caption,control],spacing:12))
        }
        preview.isEditable=false;preview.isSelectable=false;preview.isRichText=false
        preview.textContainerInset=NSSize(width:12,height:10)
        preview.string="% Preview\n\\section{Your next idea}\nEnergy: $E = mc^2$"
        let previewBox=NSScrollView();previewBox.borderType = .bezelBorder;previewBox.documentView=preview
        preview.autoresizingMask=[.width];preview.isVerticallyResizable=true;preview.textContainer?.widthTracksTextView=true
        previewBox.widthAnchor.constraint(equalToConstant:450).isActive=true;previewBox.heightAnchor.constraint(equalToConstant:115).isActive=true
        view.addArrangedSubview(previewBox)
        let footer=label("Editor appearance is saved for all projects. PDF typography comes from your LaTeX source.",size:11)
        footer.lineBreakMode = .byWordWrapping;footer.maximumNumberOfLines=2;footer.widthAnchor.constraint(equalToConstant:450).isActive=true;footer.textColor = .secondaryLabelColor
        view.addArrangedSubview(footer)
        packageSizePopup.addItems(withTitles:(Tuning.Editing.fontSizes).map{"\($0) pt"})
        packageSizePopup.target=self;packageSizePopup.action=#selector(packageSizeChanged);packageSizePopup.setAccessibilityLabel("Package reading size")
        let packageLabel=label("Package reading size",size:13)
        view.addArrangedSubview(stack([packageLabel,packageSizePopup],spacing:18))
        view.addArrangedSubview(button("Reset Editor Appearance",self,#selector(reset)))
        sync()
    }
    func sync() {
        guard let app else{return};let p=EditorPreferences.load(app.prefs)
        fontPopup.selectItem(withTitle:p.fontName);if fontPopup.indexOfSelectedItem<0 {fontPopup.selectItem(at:0)}
        sizePopup.selectItem(at:Int(p.fontSize)-Tuning.Editing.fontSizes.lowerBound);schemePopup.selectItem(withTitle:p.scheme)
        spacingPopup.selectItem(at:[1.0,1.25,1.5,2].firstIndex(of:p.lineHeight) ?? 0)
        preview.apply(p)
        packageSizePopup.selectItem(at:Int(app.packageReadingSize)-Tuning.Editing.fontSizes.lowerBound)
    }
    @objc func changed() {
        guard let app else{return}
        let value=EditorPreferences(fontName:fontPopup.titleOfSelectedItem ?? "System Monospaced",fontSize:Double(sizePopup.indexOfSelectedItem+10),scheme:schemePopup.titleOfSelectedItem ?? "System",lineHeight:[1.0,1.25,1.5,2][max(0,spacingPopup.indexOfSelectedItem)])
        app.prefs.set(try? JSONEncoder().encode(value),forKey:EditorPreferences.key)
        app.applyEditorPreferences();preview.apply(value)
    }
    @objc func packageSizeChanged() {
        guard let app else{return}
        app.prefs.set(packageSizePopup.indexOfSelectedItem+10,forKey:"packageReadingSize")
        app.packageBrowser?.refreshReadingSize()
    }
    @objc func reset() {
        guard let app else{return};app.prefs.removeObject(forKey:EditorPreferences.key);app.prefs.removeObject(forKey:"packageReadingSize");app.applyEditorPreferences();app.packageBrowser?.refreshReadingSize();sync()
    }
}

extension AppController {
    var packageReadingSize:CGFloat {
        let value=prefs.object(forKey:"packageReadingSize") as? NSNumber
        return min(CGFloat(Tuning.Editing.fontSizes.upperBound),max(CGFloat(Tuning.Editing.fontSizes.lowerBound),CGFloat(value?.doubleValue ?? Double(Tuning.Editing.defaultFontSize))))
    }
    func applyEditorPreferences() {
        let p=EditorPreferences.load(prefs)
        editor.apply(p)
        editorScroll?.appearance=p.appearance;editorScroll?.backgroundColor=p.background
        lineRuler?.appearance=p.appearance;lineRuler?.needsDisplay=true
    }
}
