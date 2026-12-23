// Draws SpaceWalk's icon: two strokes leaning together. Usage: swift scripts/make_icon.swift out.icns
import AppKit
let out = CommandLine.arguments[1]
func rep(_ px: Int) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = CGFloat(px), box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let tile = NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18)
    NSColor(srgbRed: 0.05, green: 0.17, blue: 0.19, alpha: 1).setFill(); tile.fill()
    func stroke(_ x0: CGFloat, _ x1: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ c: NSColor) {
        let p = NSBezierPath(); p.lineWidth = s * 0.115; p.lineCapStyle = .round
        p.move(to: .init(x: s * x0, y: s * y0)); p.line(to: .init(x: s * x1, y: s * y1)); c.setStroke(); p.stroke()
    }
    stroke(0.34, 0.46, 0.30, 0.70, NSColor(srgbRed: 0.31, green: 0.82, blue: 0.77, alpha: 1))
    stroke(0.54, 0.66, 0.30, 0.70, NSColor(srgbRed: 0.96, green: 0.68, blue: 0.33, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    return r
}
let set = FileManager.default.temporaryDirectory.appendingPathComponent("T-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (n, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! rep(px).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(n).png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", "-o", out, set.path]
try! p.run(); p.waitUntilExit(); try? FileManager.default.removeItem(at: set); exit(p.terminationStatus)
