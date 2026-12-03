import AppKit
let output=URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
for size in [16,32,64,128,256,512,1024] {
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
    let s=CGFloat(size)
    NSColor(calibratedRed:0.08,green:0.32,blue:0.25,alpha:1).setFill()
    NSBezierPath(roundedRect:NSRect(x:s*0.035,y:s*0.035,width:s*0.93,height:s*0.93),xRadius:s*0.22,yRadius:s*0.22).fill()
    NSColor(calibratedRed:0.40,green:0.68,blue:0.51,alpha:0.5).setFill()
    NSBezierPath(roundedRect:NSRect(x:s*0.27,y:s*0.18,width:s*0.48,height:s*0.64),xRadius:s*0.045,yRadius:s*0.045).fill()
    NSColor(calibratedRed:0.98,green:0.96,blue:0.88,alpha:1).setFill()
    NSBezierPath(roundedRect:NSRect(x:s*0.21,y:s*0.22,width:s*0.48,height:s*0.64),xRadius:s*0.045,yRadius:s*0.045).fill()
    let paragraph=NSMutableParagraphStyle();paragraph.alignment = .center
    let font=NSFont(name:"Georgia-Italic",size:s*0.50) ?? NSFont.systemFont(ofSize:s*0.50)
    ("f" as NSString).draw(in:NSRect(x:s*0.21,y:s*0.25,width:s*0.48,height:s*0.59),withAttributes:[.font:font,.foregroundColor:NSColor(calibratedRed:0.09,green:0.34,blue:0.26,alpha:1),.paragraphStyle:paragraph])
    NSGraphicsContext.restoreGraphicsState()
    let png=rep.representation(using:.png,properties:[:])!
    let names:[String]
    switch size {
    case 16:names=["icon_16x16.png"]
    case 32:names=["icon_16x16@2x.png","icon_32x32.png"]
    case 64:names=["icon_32x32@2x.png"]
    case 128:names=["icon_128x128.png"]
    case 256:names=["icon_128x128@2x.png","icon_256x256.png"]
    case 512:names=["icon_256x256@2x.png","icon_512x512.png"]
    default:names=["icon_512x512@2x.png"]
    }
    for name in names {try png.write(to:output.appendingPathComponent(name))}
}
