import AppKit
let dest = URL(fileURLWithPath:CommandLine.arguments[1])
let version = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : (ProcessInfo.processInfo.environment["VERSION"] ?? "")
guard !version.isEmpty else {
    FileHandle.standardError.write(Data("Usage: swift Packaging/Artwork.swift <dest> <version>\n".utf8))
    exit(2)
}
func color(_ hex:UInt32, _ alpha:Double = 1) -> NSColor {
    NSColor(srgbRed:Double((hex >> 16)&255)/255,green:Double((hex >> 8)&255)/255,blue:Double(hex & 255)/255,alpha:alpha)
}
func draw(_ rect:NSRect, _ size:CGSize, _ path:String, _ render:()->Void) throws {
    let img=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width),pixelsHigh:Int(size.height),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    img.size=rect.size
    let ctx=NSGraphicsContext(bitmapImageRep:img)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=ctx
    ctx.cgContext.setAllowsAntialiasing(true)
    ctx.cgContext.setShouldAntialias(true)
    render()
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    try img.representation(using:.png,properties:[:])!.write(to:dest.appendingPathComponent(path))
}
func stroke(_ path:NSBezierPath, _ width:Double, _ c:NSColor) {
    c.setStroke()
    path.lineWidth=width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.stroke()
}
func curve(_ start:NSPoint, _ c1:NSPoint, _ c2:NSPoint, _ end:NSPoint)->NSBezierPath {
    let p=NSBezierPath()
    p.move(to:start)
    p.curve(to:end,controlPoint1:c1,controlPoint2:c2)
    return p
}
func label(_ text:String, _ center:CGPoint,_ points:Double, _ weight:NSFont.Weight,_ c:NSColor) {
    let a=NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:points,weight:weight),.foregroundColor:c])
    let sz=a.size()
    a.draw(at:NSPoint(x:center.x-sz.width/2,y:center.y-sz.height/2))
}
func artwork(){
    let bg=NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:192,yRadius:192)
    NSGraphicsContext.saveGraphicsState()
    let shadow=NSShadow()
    shadow.shadowOffset=NSSize(width:0,height:-17)
    shadow.shadowColor=color(0x39140D,0.30)
    shadow.shadowBlurRadius=26
    shadow.set()
    color(0xAB4529).setFill()
    bg.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors:[color(0xAB4027),color(0xD96442),color(0xF39468)])!.draw(in:bg,angle:74)
    stroke(NSBezierPath(roundedRect:NSRect(x:104,y:104,width:816,height:816),xRadius:189,yRadius:189),6,color(0xFFFFFF,0.18))
    let cream=color(0xFFF8ED)
    let center = NSPoint(x:488,y:535)
    let r=245.0
    stroke(NSBezierPath(ovalIn:NSRect(x:center.x-r,y:center.y-r,width:2*r,height:2*r)),43,cream)
    stroke(NSBezierPath(ovalIn:NSRect(x:center.x-112,y:center.y-r,width:224,height:2*r)),33,cream)
    let eq=NSBezierPath()
    eq.move(to:NSPoint(x:center.x-r,y:center.y))
    eq.line(to:NSPoint(x:center.x+r,y:center.y))
    stroke(eq,35,cream)
    stroke(curve(NSPoint(x:296,y:690),NSPoint(x:421,y:630),NSPoint(x:555,y:630),NSPoint(x:680,y:690)),30,cream)
    stroke(curve(NSPoint(x:296,y:380),NSPoint(x:421,y:440),NSPoint(x:555,y:440),NSPoint(x:680,y:380)),30,cream)
    let circle=NSBezierPath(ovalIn:NSRect(x:538,y:197,width:283,height:283))
    stroke(circle,44,color(0xC55232))
    NSGradient(colors:[color(0x193939),color(0x2D5F5A)])!.draw(in:circle,angle:80)
    let check=NSBezierPath()
    check.move(to:NSPoint(x:609,y:340))
    check.line(to:NSPoint(x:659,y:291))
    check.line(to:NSPoint(x:753,y:390))
    stroke(check,37,cream)
}
func wall(){
    let rect=NSRect(x:0,y:0,width:660,height:406)
    NSGradient(colors:[color(0xFAF3EC),color(0xFFFDF9),color(0xFAF6EE)])!.draw(in:rect,angle:73)
    let dark=color(0x302622),secondary=color(0x61534D)
    for i in 0...12 {
        let t=Double(i)*8
        stroke(curve(NSPoint(x: -24,y:246-t),NSPoint(x:78,y:428-t),NSPoint(x:79+t,y:349),NSPoint(x:170+t,y:441)),0.85,color(0xD87A4D,0.24))
        stroke(curve(NSPoint(x: 505-t,y:-18),NSPoint(x:614-t,y:56),NSPoint(x:663,y:79+t),NSPoint(x:695,y:200+t)),0.9,color(0xD87A4D,0.25))
    }
    label("Claude US",NSPoint(x:330,y:342),35,.bold,dark)
    label("将左侧图标拖到右侧的「应用程序」文件夹",NSPoint(x:330,y:300),16,.regular,secondary)
    let arrow=NSBezierPath()
    arrow.move(to:NSPoint(x:287,y:202))
    arrow.line(to:NSPoint(x:373,y:202))
    arrow.move(to:NSPoint(x:354,y:220))
    arrow.line(to:NSPoint(x:373,y:202))
    arrow.line(to:NSPoint(x:354,y:184))
    stroke(arrow,5.5,color(0xCB5F3C))
    let divider=NSBezierPath()
    divider.move(to:NSPoint(x:96,y:88))
    divider.line(to:NSPoint(x:564,y:88))
    stroke(divider,1,color(0xDDCFC4))
    label("安装前请先退出旧版 Claude US",NSPoint(x:330,y:61),14,.medium,dark)
    label("\(version)    ·    macOS 14+    ·    Apple Silicon  /  Intel",NSPoint(x:330,y:33),12,.medium,secondary)
}
try FileManager.default.createDirectory(at:dest.appendingPathComponent("ClaudeUS.iconset"),withIntermediateDirectories:true)
for dim in [16,32,128,256,512] {
    for scale in [1,2] {
        let name="ClaudeUS.iconset/icon_\(dim)x\(dim)" + (scale==2 ? "@2x" : "") + ".png"
        try draw(NSRect(x:0,y:0,width:1024,height:1024),CGSize(width:dim*scale,height:dim*scale),name,artwork)
    }
}
for scale in [1,2] {
    try draw(NSRect(x:0,y:0,width:660,height:406),CGSize(width:660*scale,height:406*scale),scale==1 ? "Install.png":"Install@2x.png",wall)
}
