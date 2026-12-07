// Draws logo alternatives: individual PNGs in /tmp/freya-logos4 and a numbered sheet.
// Run: swift Resources/Icon/explore.swift
import AppKit

typealias C = NSColor
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { C(calibratedRed: r, green: g, blue: b, alpha: a).cgColor }
let space = CGColorSpaceCreateDeviceRGB()

struct Tile {
    let ctx: CGContext
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    var path: CGPath { CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil) }

    func begin(_ top: CGColor, _ bottom: CGColor, diagonal: Bool = true) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0, 0, 0, 0.35))
        ctx.addPath(path); ctx.setFillColor(bottom); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        let g = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: rect.minX, y: rect.maxY),
                               end: diagonal ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.minY), options: [])
    }
    func end() { ctx.restoreGState() }

    func glow(at p: CGPoint, radius: CGFloat, alpha: CGFloat, color: CGColor = rgb(1, 1, 1)) {
        let g = CGGradient(colorsSpace: space, colors: [color.copy(alpha: alpha)!, color.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
    }
    /// Notch flush with the top edge, rounded at the bottom.
    func notch(width w: CGFloat = 400, height h: CGFloat = 190, radius r: CGFloat = 80, color: CGColor = rgb(0.04, 0.03, 0.10)) {
        let nx = 512 - w / 2, top = rect.maxY
        let p = CGMutablePath()
        p.move(to: CGPoint(x: nx, y: top))
        p.addLine(to: CGPoint(x: nx, y: top - h + r))
        p.addArc(tangent1End: CGPoint(x: nx, y: top - h), tangent2End: CGPoint(x: nx + r, y: top - h), radius: r)
        p.addLine(to: CGPoint(x: nx + w - r, y: top - h))
        p.addArc(tangent1End: CGPoint(x: nx + w, y: top - h), tangent2End: CGPoint(x: nx + w, y: top - h + r), radius: r)
        p.addLine(to: CGPoint(x: nx + w, y: top))
        p.closeSubpath()
        ctx.addPath(p); ctx.setFillColor(color); ctx.fillPath()
    }
    func dot(at p: CGPoint, r: CGFloat, color: CGColor = rgb(1, 1, 1), halo: CGFloat = 0.14) {
        ctx.setFillColor(color.copy(alpha: halo)!)
        ctx.fillEllipse(in: CGRect(x: p.x - r * 1.5, y: p.y - r * 1.5, width: r * 3, height: r * 3))
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }
    func text(_ s: String, size: CGFloat, color: C, at p: CGPoint, weight: NSFont.Weight = .heavy) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
        let str = NSAttributedString(string: s, attributes: [.font: rounded, .foregroundColor: color])
        let sz = str.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        str.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }
}

let notchDot = CGPoint(x: 512 + 200 - 78, y: 924 - 95 - 8)

let bars: (Tile, CGPoint, [CGFloat], CGFloat, CGColor) -> Void = { t, c, hs, gap, color in
    let n = hs.count
    for (i, h) in hs.enumerated() {
        let x = c.x + (CGFloat(i) - CGFloat(n - 1) / 2) * gap
        let bar = CGPath(roundedRect: CGRect(x: x - 26, y: c.y - h / 2, width: 52, height: h), cornerWidth: 26, cornerHeight: 26, transform: nil)
        t.ctx.addPath(bar); t.ctx.setFillColor(color); t.ctx.fillPath()
    }
}

func pill(_ t: Tile, _ r: CGRect, _ color: CGColor) {
    t.ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(r.width, r.height) / 2, cornerHeight: min(r.width, r.height) / 2, transform: nil))
    t.ctx.setFillColor(color); t.ctx.fillPath()
}
let goldTop = rgb(1.0, 0.82, 0.45), roseBottom = rgb(0.88, 0.27, 0.42), ink = rgb(0.20, 0.05, 0.10)

func drawIcon(_ t: Tile) {             // 2 + 5
        t.begin(rgb(1.0, 0.80, 0.42), rgb(0.86, 0.26, 0.45))
        t.notch(color: rgb(0.20, 0.05, 0.10)); t.dot(at: notchDot, r: 22, color: rgb(1, 0.9, 0.62))
        bars(t, CGPoint(x: 512, y: 440), [120, 220, 320, 220, 120], 100, rgb(1, 1, 1, 0.95)); t.end() }

func render(_ draw: (Tile) -> Void, size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    draw(Tile(ctx: ctx))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = "/tmp/Freya.iconset"
try? FileManager.default.removeItem(atPath: iconset)
try FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(drawIcon, size: base).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base).png"))
    try render(drawIcon, size: base * 2).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset, "-o", "Resources/AppIcon.icns"]
try task.run(); task.waitUntilExit()
try render(drawIcon, size: 1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Resources/Icon/AppIcon-1024.png"))
print("wrote Resources/AppIcon.icns")
