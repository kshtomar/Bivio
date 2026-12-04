import AppKit

private func symbolColumn(_ children:[NSView],spacing:CGFloat)->NSView {
    var views:[NSView]=[]
    for child in children {
        if !views.isEmpty {let gap=NSView();gap.heightAnchor.constraint(equalToConstant:spacing).isActive=true;views.append(gap)}
        views.append(child)
    }
    return fillColumn(views)
}

private final class SymbolsSurfaceView:NSView {
    override var isOpaque:Bool {true}
    override func draw(_ rect:NSRect){NSColor.windowBackgroundColor.setFill();bounds.fill()}
    override func viewDidChangeEffectiveAppearance(){super.viewDidChangeEffectiveAppearance();needsDisplay=true}
}
private final class SymbolDrawingPane:NSView {
    let instruction:NSTextField,canvas:SymbolDrawingView,controls:NSView
    override var isFlipped:Bool {true}
    init(instruction:NSTextField,canvas:SymbolDrawingView,controls:NSView) {
        self.instruction=instruction;self.canvas=canvas;self.controls=controls
        super.init(frame:.zero)
        for child in [instruction,canvas,controls] {addSubview(child)}
    }
    required init?(coder:NSCoder){fatalError()}
    override func setFrameSize(_ size:NSSize){super.setFrameSize(size);positionChildren()}
    override func layout(){super.layout();positionChildren()}
    private func positionChildren() {
        guard bounds.width>48 else{return}
        let available=bounds.width-48,size=min(available,max(0,bounds.height-142))
        instruction.frame=NSRect(x:24,y:24,width:available,height:32)
        canvas.frame=NSRect(x:(bounds.width-size)/2,y:72,width:size,height:size)
        controls.frame=NSRect(x:canvas.frame.minX,y:canvas.frame.maxY+14,width:size,height:32)
    }
}

final class SymbolDrawingView:NSView {
    private(set) var strokes:[[InkPoint]]=[]
    private var current:[InkPoint]=[]
    var onChange:(()->Void)?
    override var isFlipped:Bool {true}
    override var acceptsFirstResponder:Bool {true}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame);setAccessibilityElement(true);setAccessibilityRole(.group)
        setAccessibilityLabel("Draw a symbol");setAccessibilityHelp("Draw with the mouse or trackpad, or use search to browse LaTeX commands.")
    }
    required init?(coder:NSCoder){fatalError()}
    func setStrokes(_ value:[[InkPoint]]) {strokes=Array(value.prefix(32));current=[];changed()}
    func clear(){strokes=[];current=[];changed()}
    func undoStroke(){if !strokes.isEmpty {strokes.removeLast()};current=[];changed()}
    private func changed(){needsDisplay=true;setAccessibilityValue("\(strokes.count) strokes");onChange?()}
    private func point(_ event:NSEvent)->InkPoint {
        let p=convert(event.locationInWindow,from:nil)
        return InkPoint(x:Double((max(6,min(bounds.width-6,p.x))-6)/max(1,bounds.width-12)),y:Double((max(6,min(bounds.height-6,p.y))-6)/max(1,bounds.height-12)))
    }
    override func mouseDown(with event:NSEvent){window?.makeFirstResponder(self);if strokes.count>=32{return};current=[point(event)];needsDisplay=true}
    override func mouseDragged(with event:NSEvent){guard !current.isEmpty,current.count<2048 else{return};current.append(point(event));needsDisplay=true}
    override func mouseUp(with event:NSEvent){guard !current.isEmpty else{return};current.append(point(event));strokes.append(current);current=[];changed()}
    override func keyDown(with event:NSEvent) {
        if (event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "z") || event.keyCode == 51 {undoStroke();return}
        super.keyDown(with:event)
    }
    override func draw(_ dirtyRect:NSRect) {
        let border=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:10,yRadius:10)
        NSColor.textBackgroundColor.setFill();border.fill();NSColor.separatorColor.setStroke();border.lineWidth=1;border.stroke()
        if strokes.isEmpty && current.isEmpty {
            let text="Draw a symbol" as NSString
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:17),.foregroundColor:NSColor.tertiaryLabelColor]
            let size=text.size(withAttributes:attrs);text.draw(at:NSPoint(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2),withAttributes:attrs)
        }
        NSColor.labelColor.setStroke();NSColor.labelColor.setFill()
        for normalized in strokes+(current.isEmpty ? [] : [current]) {
            let stroke=normalized.map{InkPoint(x:6+$0.x*Double(max(1,bounds.width-12)),y:6+$0.y*Double(max(1,bounds.height-12)))}
            guard let first=stroke.first else{continue}
            if stroke.count<2 || stroke.allSatisfy({hypot($0.x-first.x,$0.y-first.y)<1}) {NSBezierPath(ovalIn:NSRect(x:first.x-1.6,y:first.y-1.6,width:3.2,height:3.2)).fill();continue}
            let path=NSBezierPath();path.lineWidth=3;path.lineCapStyle = .round;path.lineJoinStyle = .round
            path.move(to:NSPoint(x:first.x,y:first.y));for point in stroke.dropFirst(){path.line(to:NSPoint(x:point.x,y:point.y))};path.stroke()
        }
    }
}
struct SymbolInsertionAnchor {
    let file:URL,session:UUID,revision:Int,range:NSRange
}
final class SymbolsBrowserController:NSObject,NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate {
    weak var app:AppController?
    let library:SymbolLibrary
    let canvas=SymbolDrawingView(frame:.zero)
    let search=NSSearchField()
    let table=NSTableView()
    let countLabel=label("",size:12,weight:.medium)
    let commandLabel=label("",size:15,weight:.medium)
    let importsLabel=NSTextField(wrappingLabelWithString:"")
    let targetLabel=label("",size:11)
    let message=NSTextField(wrappingLabelWithString:"")
    let mode=NSPopUpButton()
    var clearButton:NSButton!,undoButton:NSButton!,insertButton:NSButton!,copyButton:NSButton!,copyImportsButton:NSButton!
    private(set) var matches:[SymbolMatch]=[]
    private var ranked:[SymbolMatch]?
    private(set) var anchor:SymbolInsertionAnchor?
    private var task:SymbolRecognitionTask?
    private var debounce:Timer?
    private var split:NSSplitViewController!
    private(set) var view:NSView!
    init(app:AppController,library:SymbolLibrary) {
        self.app=app;self.library=library;super.init();makeView();canvas.onChange={ [weak self] in self?.drawingChanged() };refreshResults()
    }
    func captureInsertionPoint() {
        guard let app=app,let file=app.current,file.pathExtension.lowercased() == "tex" else{anchor=nil;updateDetails();return}
        anchor=SymbolInsertionAnchor(file:file,session:app.session,revision:app.revision,range:app.editor.selectedRange());message.isHidden=true;updateDetails()
    }
    func focus(){app?.window.makeFirstResponder(canvas)}
    private func makeView() {
        search.placeholderString="Search commands or packages";search.setAccessibilityLabel("Search LaTeX symbols");search.delegate=self
        search.widthAnchor.constraint(equalToConstant:300).isActive=true
        let header=inset(stack([label("Symbols",size:14,weight:.semibold),flexibleSpace(),search]),top:9,side:18,bottom:9)
        header.heightAnchor.constraint(equalToConstant:app?.headerHeight ?? 48).isActive=true
        let instruction=NSTextField(wrappingLabelWithString:"Sketch one symbol to find its LaTeX command.");instruction.font = .systemFont(ofSize:13);instruction.textColor = .secondaryLabelColor
        clearButton=button("Clear",self,#selector(clearDrawing));undoButton=button("Undo Stroke",self,#selector(undoStroke))
        let controls=stack([undoButton!,flexibleSpace(),clearButton!])
        let drawing=SymbolDrawingPane(instruction:instruction,canvas:canvas,controls:controls)
        let symbolColumnDefinition=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("symbol"));table.addTableColumn(symbolColumnDefinition);table.headerView=nil;table.style = .plain;table.rowHeight=62
        table.dataSource=self;table.delegate=self;table.target=self;table.doubleAction=#selector(insertSelected)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle;table.autoresizingMask=[.width];symbolColumnDefinition.resizingMask = .autoresizingMask;symbolColumnDefinition.width=480;symbolColumnDefinition.minWidth=250
        table.setAccessibilityLabel("Matching LaTeX symbols");table.toolTip="Double click a match to insert it at your source cursor"
        let scroll=NSScrollView();scroll.documentView=table;scroll.hasVerticalScroller=true
        let resultHeader=inset(stack([countLabel,flexibleSpace()]),top:12,side:14,bottom:12);resultHeader.heightAnchor.constraint(equalToConstant:42).isActive=true
        commandLabel.font = .monospacedSystemFont(ofSize:15,weight:.medium);commandLabel.isSelectable=true;commandLabel.lineBreakMode = .byTruncatingMiddle
        importsLabel.font = .monospacedSystemFont(ofSize:11,weight:.regular);importsLabel.textColor = .secondaryLabelColor;importsLabel.isSelectable=true
        targetLabel.textColor = .secondaryLabelColor
        mode.addItems(withTitles:["Automatic","Command only","Inline math"]);mode.setAccessibilityLabel("Symbol insertion format")
        mode.toolTip="Automatic adds math delimiters when the source cursor is outside math"
        insertButton=button("Insert",self,#selector(insertSelected));copyButton=button("Copy Command",self,#selector(copyCommand));copyImportsButton=button("Copy Package Lines",self,#selector(copyImports))
        copyImportsButton.controlSize = .small
        let detailText=symbolColumn([stack([commandLabel,flexibleSpace(),copyImportsButton!]),importsLabel,targetLabel],spacing:8)
        let actions=stack([mode,flexibleSpace(),copyButton!,insertButton!])
        message.font = .systemFont(ofSize:12);message.textColor = .secondaryLabelColor;message.isHidden=true
        let detail=inset(symbolColumn([detailText,actions,message],spacing:12),top:16,side:16,bottom:16)
        detail.setContentHuggingPriority(.required,for:.vertical)
        let results=fillColumn([resultHeader,NSBox.separator(),scroll,NSBox.separator(),detail])
        split=NSSplitViewController();split.splitView.dividerStyle = .thin
        for (child,min,max) in [(drawing,CGFloat(330),CGFloat(450)),(results,CGFloat(430),CGFloat(10000))] {
            let controller=NSViewController();controller.view=child
            let item=NSSplitViewItem(viewController:controller);item.minimumThickness=min;item.maximumThickness=max;item.canCollapse=false;split.addSplitViewItem(item)
        }
        let content=column(header,split.view),surface=SymbolsSurfaceView()
        surface.addSubview(content);content.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo:surface.leadingAnchor),content.trailingAnchor.constraint(equalTo:surface.trailingAnchor),content.topAnchor.constraint(equalTo:surface.topAnchor),content.bottomAnchor.constraint(equalTo:surface.bottomAnchor)])
        view=surface;view.setAccessibilityLabel("Symbols");view.isHidden=true
    }
    func drawingChanged() {
        task?.cancel();debounce?.invalidate();clearButton.isEnabled = !canvas.strokes.isEmpty;undoButton.isEnabled = !canvas.strokes.isEmpty
        guard !canvas.strokes.isEmpty else{ranked=nil;refreshResults();return}
        let strokes=canvas.strokes,task=SymbolRecognitionTask();self.task=task
        debounce=Timer.scheduledTimer(withTimeInterval:Tuning.Editing.symbolSearchDelay,repeats:false){[weak self] _ in
            guard let self=self else{return}
            self.countLabel.stringValue="Finding matches…"
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                guard let self=self else{return}
                let ranked=self.library.recognize(strokes,limit:self.library.symbols.count,task:task)
                DispatchQueue.main.async {
                    guard self.task === task,!task.cancelled else{return}
                    self.ranked=ranked;self.refreshResults()
                }
            }
        }
    }
    func controlTextDidChange(_ notification:Notification){refreshResults()}
    private func refreshResults() {
        let previous=selected?.id
        matches=library.search(search.stringValue,in:ranked,limit:ranked == nil ? library.symbols.count : search.stringValue.isEmpty ? 50 : library.symbols.count)
        table.reloadData()
        countLabel.stringValue=ranked == nil ? "\(matches.count) \(matches.count == 1 ? "symbol" : "symbols")" : "\(matches.count) closest \(matches.count == 1 ? "match" : "matches")"
        if let id=previous,let row=matches.firstIndex(where:{library.symbols[$0.index].id == id}) {table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)}
        else if !matches.isEmpty {table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)}
        clearButton.isEnabled = !canvas.strokes.isEmpty;undoButton.isEnabled = !canvas.strokes.isEmpty;updateDetails()
    }
    var selected:LibrarySymbol? {guard matches.indices.contains(table.selectedRow) else{return nil};return library.symbols[matches[table.selectedRow].index]}
    func numberOfRows(in tableView:NSTableView)->Int {matches.count}
    func tableViewSelectionDidChange(_ notification:Notification){updateDetails()}
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        let index=matches[row].index,symbol=library.symbols[index],cell=NSTableCellView()
        let glyph=NSImageView();glyph.image=library.glyph(for:index);glyph.contentTintColor = .labelColor;glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.setAccessibilityLabel(symbol.command)
        let title=label(symbol.command,size:13,weight:.medium);title.font = .monospacedSystemFont(ofSize:13,weight:.medium);title.lineBreakMode = .byTruncatingMiddle
        let subtitle=label("\(symbol.packageLabel) · \(symbol.modeLabel)\(symbol.fontenc == "OT1" ? "" : " · \(symbol.fontenc)")",size:11);subtitle.textColor = .secondaryLabelColor
        let text=symbolColumn([title,subtitle],spacing:5)
        for child in [glyph,text] {cell.addSubview(child);child.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([glyph.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:8),glyph.widthAnchor.constraint(equalToConstant:60),glyph.heightAnchor.constraint(equalToConstant:40),glyph.centerYAnchor.constraint(equalTo:cell.centerYAnchor),text.leadingAnchor.constraint(equalTo:glyph.trailingAnchor,constant:12),text.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-12),text.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        cell.textField=title;return cell
    }
    private func updateDetails() {
        let symbol=selected
        commandLabel.stringValue=symbol?.command ?? "No matching symbols"
        importsLabel.stringValue=symbol.map{$0.imports.isEmpty ? "Available in standard LaTeX." : $0.imports.joined(separator:"\n")} ?? "Try another drawing or search term."
        copyButton?.isEnabled = symbol != nil;copyImportsButton?.isEnabled = !(symbol?.imports.isEmpty ?? true)
        copyImportsButton?.isHidden = symbol?.imports.isEmpty ?? true
        insertButton?.isEnabled = symbol != nil && anchor != nil
        if let anchor=anchor,let app=app {
            let ns=app.editor.string as NSString,index=min(anchor.range.location,ns.length)
            let line=ns.substring(to:index).filter{$0 == "\n"}.count+1
            targetLabel.stringValue="Insert in \(anchor.file.lastPathComponent), line \(line)"
        } else {targetLabel.stringValue="Open a .tex file and choose an insertion point in Editor."}
    }
    @objc func clearDrawing(){canvas.clear()}
    @objc func undoStroke(){canvas.undoStroke()}
    @objc func copyCommand(){guard let symbol=selected else{return};NSPasteboard.general.clearContents();NSPasteboard.general.setString(symbol.command,forType:.string)}
    @objc func copyImports(){guard let symbol=selected else{return};NSPasteboard.general.clearContents();NSPasteboard.general.setString(symbol.imports.joined(separator:"\n"),forType:.string)}
    @objc func insertSelected() {
        guard let app=app,let symbol=selected,let anchor=anchor else{return}
        do {try app.insertLibrarySymbol(symbol,anchor:anchor,format:mode.indexOfSelectedItem);app.showEditorTab()}
        catch {message.stringValue=error.localizedDescription;message.isHidden=false}
    }
}
