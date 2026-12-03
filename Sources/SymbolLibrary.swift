import AppKit

struct InkPoint:Codable,Equatable {
    let x:Double,y:Double
    init(x:Double,y:Double){self.x=x;self.y=y}
    init(_ point:NSPoint){x=Double(point.x);y=Double(point.y)}
}
struct LibrarySymbol:Codable,Equatable {
    let id:String,command:String,package:String,fontenc:String
    let math:Bool,text:Bool
    let preview:[Int]?
    let samples:Int
    var modeLabel:String {math && text ? "Math or text" : math ? "Math" : "Text"}
    var packageLabel:String {package == "latex2e" ? "Built-in" : package}
    var imports:[String] {
        var lines:[String]=[]
        if fontenc != "OT1" {lines.append("\\usepackage[\(fontenc)]{fontenc}")}
        if package != "latex2e" {lines.append("\\usepackage{\(package)}")}
        return lines
    }
}
struct SymbolMatch {let index:Int,score:Double}
struct SymbolTemplate {let symbol:Int,points:[InkPoint]}
final class SymbolRecognitionTask {
    private let lock=NSLock();private var value=false
    func cancel(){lock.lock();value=true;lock.unlock()}
    var cancelled:Bool {lock.lock();defer{lock.unlock()};return value}
}

/// Local handwriting library. Catalog/previews are MIT licensed; handwriting examples and
/// the derivative template database are ODbL. See Vendor/Symbols/UPSTREAM.md.
final class SymbolLibrary {
    let symbols:[LibrarySymbol]
    let templates:[SymbolTemplate]
    let folder:URL
    private var sprite:NSImage?
    private var glyphs:[Int:NSImage]=[:]
    init(folder:URL)throws {
        self.folder=folder
        struct Catalog:Decodable {let version:Int,symbols:[LibrarySymbol]}
        let catalog=try JSONDecoder().decode(Catalog.self,from:Data(contentsOf:folder.appendingPathComponent("catalog.json")))
        guard catalog.version == 1 else{throw AgentError("SYMBOL_LIBRARY","Unknown symbol catalog version")}
        symbols=catalog.symbols
        let data=[UInt8](try Data(contentsOf:folder.appendingPathComponent("templates.bin")))
        guard data.count>=12,String(bytes:data.prefix(8),encoding:.ascii) == "LWSYM001" else{throw AgentError("SYMBOL_LIBRARY","Invalid handwriting database")}
        var offset=8
        func uint(_ bytes:Int)throws->Int {
            guard offset+bytes<=data.count else{throw AgentError("SYMBOL_LIBRARY","Truncated handwriting database")}
            var value=0;for j in 0..<bytes {value |= Int(data[offset+j]) << (8*j)};offset += bytes;return value
        }
        let count=try uint(4);guard count<100_000 else{throw AgentError("SYMBOL_LIBRARY","Handwriting database exceeds supported size")}
        var samples:[SymbolTemplate]=[];samples.reserveCapacity(count)
        for _ in 0..<count {
            let symbol=try uint(2),length=try uint(2)
            guard symbol<symbols.count,length>0,length<=1024 else{throw AgentError("SYMBOL_LIBRARY","Invalid handwriting sample")}
            var points:[InkPoint]=[];points.reserveCapacity(length)
            for _ in 0..<length {let x=try uint(2),y=try uint(2);points.append(InkPoint(x:Double(x)/65535,y:Double(y)/65535))}
            samples.append(SymbolTemplate(symbol:symbol,points:points))
        }
        guard offset == data.count else{throw AgentError("SYMBOL_LIBRARY","Unexpected handwriting database contents")}
        templates=samples
    }
    /// Called on the main thread by the native result list. Atlas ink is an alpha mask, so it
    /// follows the system text color in light and dark appearances.
    func glyph(for index:Int)->NSImage? {
        if let image=glyphs[index] {return image}
        guard symbols.indices.contains(index),let crop=symbols[index].preview,crop.count == 4 else{return nil}
        if sprite == nil {sprite=NSImage(contentsOf:folder.appendingPathComponent("previews.png"))}
        guard let sprite=sprite else{return nil}
        let size=NSSize(width:crop[2],height:crop[3]),image=NSImage(size:size)
        image.lockFocus()
        sprite.draw(in:NSRect(origin:.zero,size:size),from:NSRect(x:CGFloat(crop[0]),y:sprite.size.height-CGFloat(crop[1]+crop[3]),width:size.width,height:size.height),operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
        image.unlockFocus();image.isTemplate=true;glyphs[index]=image;return image
    }
    func search(_ query:String,in matches:[SymbolMatch]?=nil,limit:Int=200)->[SymbolMatch] {
        let words=query.lowercased().split(whereSeparator:{$0.isWhitespace}).map(String.init)
        let pool=matches ?? symbols.indices.map{SymbolMatch(index:$0,score:0)}
        return Array(pool.lazy.filter{match in
            let symbol=self.symbols[match.index]
            let text="\(symbol.command) \(symbol.packageLabel) \(symbol.fontenc) \(symbol.modeLabel)".lowercased()
            return words.allSatisfy{text.contains($0)}
        }.prefix(limit))
    }
    func recognize(_ strokes:[[InkPoint]],limit:Int=50,task:SymbolRecognitionTask?=nil)->[SymbolMatch] {
        recognizeProcessed(Self.preprocess(strokes).flatMap{$0},limit:limit,task:task)
    }
    func recognizeProcessed(_ points:[InkPoint],limit:Int=50,task:SymbolRecognitionTask?=nil)->[SymbolMatch] {
        guard !points.isEmpty,points.count<=1024 else{return []}
        var first=[Double](repeating:.infinity,count:symbols.count),second=first
        for (i,sample) in templates.enumerated() {
            if i%256 == 0,task?.cancelled == true {return []}
            let score=Self.greedyDistance(points,sample.points),index=sample.symbol
            if score<first[index] {second[index]=first[index];first[index]=score}
            else if score<second[index] {second[index]=score}
        }
        return Array(symbols.indices.filter{first[$0].isFinite}.map{index in
            SymbolMatch(index:index,score:second[index].isFinite ? (first[index]+second[index])/2 : first[index])
        }.sorted{a,b in
            if abs(a.score-b.score)>1e-10 {return a.score<b.score}
            let x=symbols[a.index],y=symbols[b.index]
            if (x.package == "latex2e") != (y.package == "latex2e") {return x.package == "latex2e"}
            return x.command<y.command
        }.prefix(limit))
    }
    /// Adapted from Detexify's MIT-licensed preprocessing: smooth each stroke, fit it into a
    /// unit square with aspect ratio intact, resample ten points and retain sharp turns.
    static func preprocess(_ strokes:[[InkPoint]])->[[InkPoint]] {
        strokes.prefix(32).compactMap {input in
            var unique:[InkPoint]=[]
            for p in input where p.x.isFinite && p.y.isFinite {if unique.last.map({hypot($0.x-p.x,$0.y-p.y)>1e-8}) ?? true {unique.append(p)}}
            guard !unique.isEmpty else{return nil}
            var smooth=unique
            if unique.count>=3 {for i in 1..<(unique.count-1) {smooth[i]=InkPoint(x:(unique[i-1].x+unique[i].x+unique[i+1].x)/3,y:(unique[i-1].y+unique[i].y+unique[i+1].y)/3)}}
            let minX=smooth.map(\.x).min()!,maxX=smooth.map(\.x).max()!,minY=smooth.map(\.y).min()!,maxY=smooth.map(\.y).max()!
            let size=max(maxX-minX,maxY-minY)
            guard size>1e-9 else{return [InkPoint(x:0.5,y:0.5)]}
            let fit=smooth.map{InkPoint(x:($0.x-minX)/size+(1-(maxX-minX)/size)/2,y:($0.y-minY)/size+(1-(maxY-minY)/size)/2)}
            let resampled=resample(fit,count:10)
            guard resampled.count>=3 else{return resampled}
            var dominant=[resampled[0]];var i=0
            while i+2<resampled.count {
                let a=dominant.last!,b=resampled[i+1],c=resampled[i+2]
                let vx=b.x-a.x,vy=b.y-a.y,wx=c.x-b.x,wy=c.y-b.y
                let norms=hypot(vx,vy)*hypot(wx,wy)
                let angle=norms>1e-12 ? acos(max(-1,min(1,(vx*wx+vy*wy)/norms))) : 0
                if angle>=Double.pi/12 {dominant.append(b)}
                i += 1
            }
            dominant.append(resampled.last!);return dominant
        }
    }
    static func resample(_ points:[InkPoint],count:Int)->[InkPoint] {
        guard points.count>1 else{return points}
        var lengths=[Double](repeating:0,count:points.count)
        for i in 1..<points.count {lengths[i]=lengths[i-1]+hypot(points[i].x-points[i-1].x,points[i].y-points[i-1].y)}
        guard let total=lengths.last,total>1e-10 else{return [points[0]]}
        var result:[InkPoint]=[];var segment=1
        for n in 0..<count {
            let target=total*Double(n)/Double(count-1)
            while segment<points.count-1 && lengths[segment]<target {segment += 1}
            let before=points[segment-1],after=points[segment],span=lengths[segment]-lengths[segment-1]
            let t=span>1e-12 ? (target-lengths[segment-1])/span : 0
            result.append(InkPoint(x:before.x+t*(after.x-before.x),y:before.y+t*(after.y-before.y)))
        }
        return result
    }
    /// Greedy dynamic-time-warping distance, as used in Detexify's original local backend.
    static func greedyDistance(_ a:[InkPoint],_ b:[InkPoint])->Double {
        guard !a.isEmpty,!b.isEmpty else{return .infinity}
        func distance(_ i:Int,_ j:Int)->Double {abs(a[i].x-b[j].x)+abs(a[i].y-b[j].y)}
        var i=0,j=0,total=distance(0,0),count=1
        while true {
            if i == a.count-1 {for k in j..<b.count {total += distance(i,k);count += 1};break}
            if j == b.count-1 {for k in i..<a.count {total += distance(k,j);count += 1};break}
            let left=distance(i+1,j),middle=distance(i+1,j+1),right=distance(i,j+1)
            if left<=middle && left<=right {i += 1;total += left}
            else if middle<=right {i += 1;j += 1;total += middle}
            else {j += 1;total += right}
            count += 1
        }
        return total/Double(count)
    }
}
