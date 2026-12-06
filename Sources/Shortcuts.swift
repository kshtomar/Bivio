import AppKit

struct KeyBinding:Codable,Equatable {
    var key:String
    var modifiers:UInt
    init(_ key:String="",_ flags:NSEvent.ModifierFlags=[]) {self.key=key;modifiers=flags.rawValue}
    var flags:NSEvent.ModifierFlags {NSEvent.ModifierFlags(rawValue:modifiers)}
    var title:String {
        guard !key.isEmpty else{return "Not assigned"}
        let symbols:[(NSEvent.ModifierFlags,String)]=[(.control,"⌃"),(.option,"⌥"),(.shift,"⇧"),(.command,"⌘")]
        return symbols.filter{flags.contains($0.0)}.map{$0.1}.joined() + (key == "\r" ? "↩" : key.uppercased())
    }
}

struct LatexShortcut {
    let id:String,title:String,detail:String,defaultBinding:KeyBinding
    static let all:[LatexShortcut]=[
        .init(id:"compile",title:"Recompile",detail:"Save and compile the project",defaultBinding:KeyBinding("\r",.command)),
        .init(id:"bold",title:"Bold",detail:"\\textbf{selection}",defaultBinding:KeyBinding("b",.command)),
        .init(id:"italic",title:"Italic",detail:"\\textit{selection}",defaultBinding:KeyBinding("i",.command)),
        .init(id:"comment",title:"Toggle Comment",detail:"Comment or uncomment selected lines",defaultBinding:KeyBinding("/",.command)),
        .init(id:"section",title:"Section",detail:"\\section{title}",defaultBinding:KeyBinding()),
        .init(id:"equation",title:"Equation",detail:"\\begin{equation} … \\end{equation}",defaultBinding:KeyBinding()),
        .init(id:"figure",title:"Figure",detail:"Figure with caption",defaultBinding:KeyBinding()),
        .init(id:"list",title:"Itemized List",detail:"\\begin{itemize} … \\end{itemize}",defaultBinding:KeyBinding()),
        .init(id:"table",title:"Table",detail:"Two-column tabular environment",defaultBinding:KeyBinding()),
        .init(id:"math",title:"Inline Math",detail:"\\(selection\\)",defaultBinding:KeyBinding()),
        .init(id:"fraction",title:"Fraction",detail:"\\frac{numerator}{denominator}",defaultBinding:KeyBinding()),
        .init(id:"reference",title:"Reference",detail:"\\ref{label}",defaultBinding:KeyBinding())
    ]
}

final class ShortcutRecorder:NSButton {
    var binding=KeyBinding() {didSet {if !recording {title=binding.title}}}
    var onRecord:((KeyBinding)->String?)?
    var onMessage:((String)->Void)?
    var recording=false
    override var acceptsFirstResponder:Bool {true}
    init() {super.init(frame:.zero);bezelStyle = .rounded;target=self;action=#selector(start);title="Not assigned"}
    required init?(coder:NSCoder) {fatalError()}
    @objc func start() {window?.makeFirstResponder(self);recording=true;title="Press keys…";onMessage?("Press a shortcut. Escape cancels; Delete clears it.")}
    override func resignFirstResponder()->Bool {recording=false;title=binding.title;return super.resignFirstResponder()}
    @discardableResult func accept(_ event:NSEvent)->Bool {
        guard recording else{return false}
        if event.keyCode == 53 {recording=false;title=binding.title;onMessage?("");return true}
        let flags=event.modifierFlags.intersection([.command,.control,.option,.shift])
        let clear=(event.keyCode == 51 || event.keyCode == 117) && flags.isEmpty
        let key=event.keyCode == 36 ? "\r" : (event.charactersIgnoringModifiers ?? "").lowercased()
        guard clear || ((flags.contains(.command) || flags.contains(.control)) && key.count == 1 && (key == "\r" || key.unicodeScalars.allSatisfy{(32...126).contains(Int($0.value))})) else {onMessage?("Use Command or Control with a letter, number or punctuation key.");return true}
        let proposed=clear ? KeyBinding() : KeyBinding(key,flags)
        if let error=onRecord?(proposed) {onMessage?(error);return true}
        binding=proposed;recording=false;title=binding.title;onMessage?("");return true
    }
    override func keyDown(with event:NSEvent) {if !accept(event) {super.keyDown(with:event)}}
}
final class SettingsFlippedView:NSView {override var isFlipped:Bool {true}}
final class BivioSettingsWindow:NSWindow {
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if let recorder=firstResponder as? ShortcutRecorder,recorder.accept(event) {return true}
        return super.performKeyEquivalent(with:event)
    }
}

final class ShortcutSettingsController:NSObject {
    weak var app:AppController?
    let view=NSStackView()
    let message=NSTextField(wrappingLabelWithString:"")
    var recorders:[String:ShortcutRecorder]=[:]
    init(app:AppController) {
        self.app=app;super.init()
        view.orientation = .vertical;view.alignment = .leading;view.spacing=12
        let note=NSTextField(wrappingLabelWithString:"Familiar Overleaf defaults work immediately. Click a shortcut to change it. Extra snippets start unassigned. In the editor, type a command such as \\frac and press Tab to add its braces; Tab then moves to the next field.")
        note.font = .systemFont(ofSize:12);note.textColor = .secondaryLabelColor
        note.widthAnchor.constraint(equalToConstant:460).isActive=true
        view.addArrangedSubview(note)
        let rows=NSStackView();rows.orientation = .vertical;rows.alignment = .leading;rows.spacing=8
        for shortcut in LatexShortcut.all {
            let title=label(shortcut.title,size:13,weight:.medium)
            let detail=label(shortcut.detail,size:11);detail.textColor = .secondaryLabelColor;detail.lineBreakMode = .byTruncatingTail
            let caption=stack([title,detail],vertical:true,spacing:2);caption.widthAnchor.constraint(equalToConstant:280).isActive=true
            let recorder=ShortcutRecorder();recorder.binding=app.shortcutBinding(shortcut.id)
            recorder.widthAnchor.constraint(equalToConstant:142).isActive=true
            recorder.setAccessibilityLabel("\(shortcut.title) shortcut")
            recorder.onRecord={ [weak app] binding in app?.setShortcut(shortcut.id,binding) }
            recorder.onMessage={ [weak self] text in self?.message.stringValue=text }
            recorders[shortcut.id]=recorder
            rows.addArrangedSubview(stack([caption,recorder],spacing:14))
        }
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.borderType = .bezelBorder
        let doc=SettingsFlippedView();scroll.documentView=doc;rows.translatesAutoresizingMaskIntoConstraints=false;doc.addSubview(rows);doc.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([doc.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),rows.leadingAnchor.constraint(equalTo:doc.leadingAnchor,constant:10),rows.trailingAnchor.constraint(equalTo:doc.trailingAnchor,constant:-10),rows.topAnchor.constraint(equalTo:doc.topAnchor,constant:10),rows.bottomAnchor.constraint(equalTo:doc.bottomAnchor,constant:-10)])
        scroll.widthAnchor.constraint(equalToConstant:480).isActive=true;scroll.heightAnchor.constraint(equalToConstant:430).isActive=true
        view.addArrangedSubview(scroll)
        message.font = .systemFont(ofSize:11);message.textColor = .secondaryLabelColor;message.widthAnchor.constraint(equalToConstant:460).isActive=true
        view.addArrangedSubview(message)
        view.addArrangedSubview(button("Restore Default Shortcuts",self,#selector(reset)))
    }
    @objc func reset() {app?.prefs.removeObject(forKey:"latexShortcuts");app?.refreshShortcutMenus();for (id,recorder) in recorders {recorder.recording=false;recorder.binding=app?.shortcutBinding(id) ?? KeyBinding()};message.stringValue=""}
}

extension AppController:NSMenuItemValidation {
    func shortcutBinding(_ id:String)->KeyBinding {
        let values=prefs.data(forKey:"latexShortcuts").flatMap{try? JSONDecoder().decode([String:KeyBinding].self,from:$0)} ?? [:]
        return values[id] ?? LatexShortcut.all.first{$0.id == id}?.defaultBinding ?? KeyBinding()
    }
    func setShortcut(_ id:String,_ binding:KeyBinding)->String? {
        guard LatexShortcut.all.contains(where:{$0.id == id}) else{return "Unknown command."}
        if !binding.key.isEmpty {
            if let other=LatexShortcut.all.first(where:{$0.id != id && shortcutBinding($0.id) == binding}) {return "Already used by \(other.title)."}
            func conflict(_ menu:NSMenu)->String? {
                for item in menu.items {
                    if let sub=item.submenu,let title=conflict(sub) {return title}
                    if item.representedObject as? String == id || item.representedObject as? String == "compile" {continue}
                    var flags=item.keyEquivalentModifierMask.intersection([.command,.control,.option,.shift])
                    if item.keyEquivalent != item.keyEquivalent.lowercased() {flags.insert(.shift)}
                    if !item.keyEquivalent.isEmpty && item.keyEquivalent.lowercased() == binding.key && flags.rawValue == binding.modifiers {return item.title}
                };return nil
            }
            if let menu=NSApp.mainMenu,let title=conflict(menu) {return "Reserved for \(title)."}
            if binding.flags == .command && ["w","m","h","q","s","o","n","z","x","c","v","a",","].contains(binding.key) {return "That shortcut is reserved for a standard Mac action."}
            if binding.flags == [.command,.shift] && ["3","4","5"].contains(binding.key) {return "That shortcut is reserved for macOS screenshots."}
        }
        var values=prefs.data(forKey:"latexShortcuts").flatMap{try? JSONDecoder().decode([String:KeyBinding].self,from:$0)} ?? [:]
        values[id]=binding;prefs.set(try? JSONEncoder().encode(values),forKey:"latexShortcuts");refreshShortcutMenus();return nil
    }
    func refreshShortcutMenus() {
        func visit(_ menu:NSMenu) {for item in menu.items {if let sub=item.submenu {visit(sub)};if let id=item.representedObject as? String,LatexShortcut.all.contains(where:{$0.id == id}) {let binding=shortcutBinding(id);item.keyEquivalent=binding.key;item.keyEquivalentModifierMask=binding.flags}}}
        if let menu=NSApp.mainMenu {visit(menu)}
    }
    var canInsertLatexCommand:Bool {window?.isKeyWindow == true && current?.pathExtension.lowercased() == "tex" && !packagesShown && !symbolsShown && window.firstResponder === editor}
    func validateMenuItem(_ item:NSMenuItem)->Bool {
        if item.action == #selector(importPDF) { return !pdfImporting && !isBuilding && !isInstalling }
        if item.action == #selector(insertLatexCommand(_:)) {return canInsertLatexCommand}
        if [#selector(contextRename(_:)),#selector(contextSetMain(_:)),#selector(contextDelete(_:))].contains(item.action) {return !isBuilding}
        if item.action == #selector(exportPDF) {return main != nil}
        if item.action == #selector(zoomIn) {return pdf.document != nil && pdf.scaleFactor < pdf.maxScaleFactor}
        if item.action == #selector(zoomOut) {return pdf.document != nil && pdf.scaleFactor > pdf.minScaleFactor}
        if item.action == #selector(fitPDF) {return pdf.document != nil}
        return true
    }
    @objc func insertLatexCommand(_ item:NSMenuItem) {guard canInsertLatexCommand,let id=item.representedObject as? String else{return};performLatexCommand(id)}
    func performLatexCommand(_ id:String) {
        guard current?.pathExtension.lowercased() == "tex" else{return}
        if id == "compile" {compileAction();return}
        window.makeFirstResponder(editor)
        let text=editor.string as NSString,selection=editor.selectedRange()
        guard selection.location != NSNotFound,NSMaxRange(selection)<=text.length else{return}
        let selected=text.substring(with:selection)
        if id == "comment" {toggleSourceComments();return}
        // `fields` are further placeholders in the suffix: Tab selects each in turn, then leaves the snippet.
        var prefix="",suffix="",placeholder="",fields:[String]=[]
        switch id {
        case "bold":prefix="\\textbf{";suffix="}";placeholder="text"
        case "italic":prefix="\\textit{";suffix="}";placeholder="text"
        case "math":prefix="\\(";suffix="\\)";placeholder="x"
        case "fraction":prefix="\\frac{";suffix="}{denominator}";placeholder="numerator";fields=["denominator"]
        case "reference":prefix="\\ref{";suffix="}";placeholder="label"
        case "section":prefix="\\section{";suffix="}\n";placeholder="Section title"
        case "equation":prefix="\\begin{equation}\n    ";suffix="\n\\end{equation}\n";placeholder="E = mc^2"
        case "figure":prefix="\\begin{figure}[htbp]\n    \\centering\n    % \\includegraphics[width=0.8\\linewidth]{figure.pdf}\n    \\caption{";suffix="}\n\\end{figure}\n";placeholder="Your caption"
        case "list":prefix="\\begin{itemize}\n    \\item ";suffix="\n    \\item Second item\n\\end{itemize}\n";placeholder="First item";fields=["Second item"]
        case "table":prefix="\\begin{tabular}{ll}\n    ";suffix=" & Value \\\\\n    First & 1 \\\\\n\\end{tabular}\n";placeholder="Heading";fields=["Value","First","1"]
        default:return
        }
        if ["bold","italic","math"].contains(id),selection.location >= (prefix as NSString).length,NSMaxRange(selection)+(suffix as NSString).length<=text.length,
           text.substring(with:NSRange(location:selection.location-(prefix as NSString).length,length:(prefix as NSString).length)) == prefix,
           text.substring(with:NSRange(location:NSMaxRange(selection),length:(suffix as NSString).length)) == suffix {
            let range=NSRange(location:selection.location-(prefix as NSString).length,length:selection.length+(prefix as NSString).length+(suffix as NSString).length)
            editor.insertText(selected,replacementRange:range);editor.setSelectedRange(NSRange(location:range.location,length:selection.length));return
        }
        let body=selected.isEmpty ? placeholder : selected
        editor.insertText(prefix+body+suffix,replacementRange:selection)
        let first=NSRange(location:selection.location+(prefix as NSString).length,length:(body as NSString).length)
        editor.setSelectedRange(first)
        let end=NSMaxRange(first)+(suffix as NSString).length,source=editor.string as NSString
        var stops=[first]
        for field in fields {
            let from=NSMaxRange(stops[stops.count-1])
            let found=source.range(of:field,options:.literal,range:NSRange(location:from,length:end-from))
            if found.location != NSNotFound {stops.append(found)}
        }
        editor.beginSnippet(SnippetFields(start:selection.location,fields:stops,exit:end))
    }
    func toggleSourceComments() {
        let text=editor.string as NSString,selected=editor.selectedRange()
        let start=text.lineRange(for:NSRange(location:selected.location,length:0)).location
        let last=selected.length>0 ? NSMaxRange(selected)-1 : selected.location
        let end=NSMaxRange(text.lineRange(for:NSRange(location:last,length:0)))
        let range=NSRange(location:start,length:end-start),body=text.substring(with:range)
        var lines=body.components(separatedBy:"\n")
        let nonempty=lines.filter{!$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
        let uncomment = !nonempty.isEmpty && nonempty.allSatisfy{$0.trimmingCharacters(in:.whitespaces).hasPrefix("%")}
        for index in lines.indices {
            let line=lines[index];if line.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {continue}
            let indent=String(line.prefix{$0 == " " || $0 == "\t"})
            let rest=String(line.dropFirst(indent.count))
            lines[index]=indent+(uncomment ? String(rest.dropFirst(rest.hasPrefix("% ") ? 2 : 1)) : "% "+rest)
        }
        let replacement=lines.joined(separator:"\n")
        editor.insertText(replacement,replacementRange:range)
        editor.setSelectedRange(NSRange(location:start,length:(replacement as NSString).length))
    }
}
