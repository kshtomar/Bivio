import AppKit

final class SourceClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds:NSRect)->NSRect {
        var rect=super.constrainBoundsRect(proposedBounds);rect.origin.x=0;return rect
    }
    override func setBoundsOrigin(_ newOrigin:NSPoint) {
        super.setBoundsOrigin(NSPoint(x:0,y:newOrigin.y))
    }
}

final class LatexEditor: NSTextView {
    var onSave: (() -> Void)?
    var onNavigateToPDF: ((Int) -> Void)?
    override func mouseDown(with event:NSEvent) {
        let index=characterIndexForInsertion(at:convert(event.locationInWindow,from:nil))
        super.mouseDown(with:event)
        if event.clickCount >= 2 {onNavigateToPDF?(index)}
    }
    var sourceFontSize:CGFloat=13
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "s" {
            onSave?(); return
        }
        super.keyDown(with: event)
    }
    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }
    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let range = ns.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let line = ns.substring(with: NSRange(location: range.location, length: selectedRange().location-range.location))
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        super.insertNewline(sender)
        if !indent.isEmpty { insertText(indent, replacementRange: selectedRange()) }
    }
    func highlight() {
        guard let store = textStorage else { return }
        let all = NSRange(location: 0, length: store.length)
        store.beginEditing()
        store.addAttributes([.foregroundColor: NSColor.labelColor,
                             .font: NSFont.monospacedSystemFont(ofSize: sourceFontSize, weight: .regular)], range: all)
        let patterns: [(String, NSColor)] = [
            (#"\\[a-zA-Z@]+\*?|\\[^a-zA-Z]"#, NSColor.systemBlue),
            (#"\{[^{}\n]*\}"#, NSColor.systemBrown),
            (#"\$[^$\n]*\$"#, NSColor.systemPurple),
            (#"(?m)(?<!\\)%.*$"#, NSColor.secondaryLabelColor)
        ]
        for (pattern, color) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: string, range: all) {
                store.addAttribute(.foregroundColor, value: color, range: match.range)
            }
        }
        store.endEditing()
        typingAttributes=[.font:NSFont.monospacedSystemFont(ofSize:sourceFontSize,weight:.regular),.foregroundColor:NSColor.labelColor]
    }
}

struct GutterLabel { let number:Int;let y:CGFloat }
final class LineRuler: NSView {
    let ruleThickness:CGFloat=46
    weak var editor: NSTextView?
    override var isFlipped:Bool {true}
    init(editor: NSTextView, scroll: NSScrollView) {
        self.editor = editor
        super.init(frame:.zero)
        setAccessibilityElement(false)
    }
    required init(coder: NSCoder) { fatalError() }
    // Source line numbers are attached to logical lines, not wrapped visual lines.
    // Do not invent an extra EOF line unless the text ends in a newline.
    func visibleLabels()->[GutterLabel] {
        guard let text=editor,let layout=text.layoutManager,let container=text.textContainer else{return []}
        layout.ensureLayout(for:container)
        let ns=text.string as NSString
        let origin=text.textContainerOrigin
        var visible=text.visibleRect;visible.origin.x -= origin.x;visible.origin.y -= origin.y
        let glyphs=layout.glyphRange(forBoundingRect:visible,in:container)
        let chars=layout.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        var index=ns.lineRange(for:NSRange(location:min(chars.location,ns.length),length:0)).location
        var number=1 + ns.substring(to:index).filter{$0 == "\n"}.count
        let hasFinalEmpty=ns.length == 0 || ns.substring(from:ns.length-1) == "\n"
        var result:[GutterLabel]=[]
        while index<ns.length || (index == ns.length && hasFinalEmpty) {
            if index>NSMaxRange(chars) {break}
            let fragment:NSRect
            if index<ns.length {
                let glyph=layout.glyphIndexForCharacter(at:index)
                fragment=layout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            } else {fragment=layout.extraLineFragmentRect}
            let point=convert(NSPoint(x:origin.x,y:origin.y+fragment.minY),from:text)
            if point.y+fragment.height>=0 && point.y<=bounds.height {
                result.append(GutterLabel(number:number,y:point.y+1))
            }
            if index == ns.length {break}
            index=NSMaxRange(ns.lineRange(for:NSRange(location:index,length:0)));number += 1
        }
        return result
    }
    override func draw(_ rect: NSRect) {
        NSColor.windowBackgroundColor.setFill();bounds.fill()
        let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.regular),.foregroundColor:NSColor.secondaryLabelColor]
        for item in visibleLabels() {
            let label="\(item.number)" as NSString
            label.draw(at:NSPoint(x:ruleThickness-label.size(withAttributes:attrs).width-9,y:item.y),withAttributes:attrs)
        }
    }
}
