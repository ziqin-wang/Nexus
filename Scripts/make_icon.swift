// Renders the original NEXUS app icon (hexagonal node constellation) and builds AppIcon.icns.
// Usage: swift Scripts/make_icon.swift <output-dir>
import AppKit
import CoreGraphics

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let iconset = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.interpolationQuality = .high

    // Body: macOS icon grid (824pt body, 100pt margin), continuous-corner rounded rect.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.35))
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(0x0B0C18))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    // Background gradient: deep indigo to ink.
    let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x262B63), rgb(0x12142E), rgb(0x07080F)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Soft radial glow behind the constellation.
    let glow = CGGradient(colorsSpace: cs, colors: [rgb(0x5B6CFF, 0.55), rgb(0x5B6CFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 520), startRadius: 0, endCenter: CGPoint(x: 512, y: 520), endRadius: 360, options: [])
    // Faint grid for an "infrastructure" texture.
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.035))
    ctx.setLineWidth(2)
    var g: CGFloat = 132
    while g < 924 { ctx.move(to: CGPoint(x: g, y: 100)); ctx.addLine(to: CGPoint(x: g, y: 924)); ctx.move(to: CGPoint(x: 100, y: g)); ctx.addLine(to: CGPoint(x: 924, y: g)); g += 64 }
    ctx.strokePath()

    let c = CGPoint(x: 512, y: 512)
    let r: CGFloat = 238
    var pts: [CGPoint] = []
    for i in 0..<6 {
        let a = Double(i) * .pi / 3 + .pi / 2
        pts.append(CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
    }
    // Orbit ring
    ctx.setStrokeColor(rgb(0x8291FF, 0.18))
    ctx.setLineWidth(3)
    ctx.addEllipse(in: CGRect(x: c.x - r - 46, y: c.y - r - 46, width: (r + 46) * 2, height: (r + 46) * 2))
    ctx.strokePath()

    // Links: hexagon perimeter + spokes, drawn with a gradient stroke.
    let links = CGMutablePath()
    links.move(to: pts[0]); for p in pts.dropFirst() { links.addLine(to: p) }; links.closeSubpath()
    for p in pts { links.move(to: c); links.addLine(to: p) }
    links.move(to: pts[0]); links.addLine(to: pts[3])
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: rgb(0x7F8CFF, 0.8))
    ctx.addPath(links)
    ctx.setLineWidth(15)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let lg = CGGradient(colorsSpace: cs, colors: [rgb(0x9AA6FF), rgb(0x3FD8C2)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(lg, start: CGPoint(x: 300, y: 800), end: CGPoint(x: 740, y: 220), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Nodes
    for (i, p) in pts.enumerated() {
        let d: CGFloat = 74
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 22, color: i % 2 == 0 ? rgb(0x8C98FF, 0.9) : rgb(0x3FD8C2, 0.9))
        ctx.setFillColor(i % 2 == 0 ? rgb(0xB6BEFF) : rgb(0x5FE6D2))
        ctx.fillEllipse(in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
        ctx.restoreGState()
        ctx.setFillColor(rgb(0x0E1020))
        ctx.fillEllipse(in: CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30))
    }
    // Core node
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: rgb(0xFFFFFF, 0.9))
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: c.x - 62, y: c.y - 62, width: 124, height: 124))
    ctx.restoreGState()
    ctx.setFillColor(rgb(0x4F5FF0))
    ctx.fillEllipse(in: CGRect(x: c.x - 26, y: c.y - 26, width: 52, height: 52))

    // Top highlight
    let hl = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.14), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 700), options: [])
    ctx.restoreGState()

    // Hairline edge
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.12))
    ctx.setLineWidth(3)
    ctx.strokePath()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in specs {
    try render(size: px).write(to: iconset.appendingPathComponent("\(name).png"))
}
try render(size: 1024).write(to: outDir.appendingPathComponent("AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
try p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "AppIcon.icns written" : "iconutil failed")
