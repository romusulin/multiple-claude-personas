// Renders the app icon (original artwork) into an .iconset folder: two accounts, one
// teal and one orange, with arrows switching between them on a dark tile.
// Usage: swift scripts/make_icon.swift <output.iconset>

import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}

func isolated(_ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func setShadow(_ color: NSColor, blur: CGFloat, dy: CGFloat) {
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: dy)
    shadow.set()
}

/// A gradient disc holding a head-and-shoulders silhouette.
/// `ring` adds a border and shadow that lift it above whatever is behind.
func avatar(x: CGFloat, y: CGFloat, r: CGFloat, from top: UInt32, to bottom: UInt32, ring: NSColor? = nil) {
    if let ring {
        isolated {
            setShadow(.black.withAlphaComponent(0.35), blur: 40, dy: -16)
            ring.setFill()
            circle(x, y, r + 24).fill()
        }
    }
    let disc = circle(x, y, r)
    NSGradient(starting: color(top), ending: color(bottom))!.draw(in: disc, angle: -70)
    isolated {
        disc.addClip()
        color(0xFFFBF5).setFill()
        circle(x, y + r * 0.22, r * 0.33).fill()
        NSBezierPath(ovalIn: NSRect(x: x - r * 0.66, y: y - r * 1.18, width: r * 1.32, height: r * 1.06)).fill()
    }
}

/// A clockwise arc around the tile centre ending in an arrowhead. Angles are in degrees.
func switchArrow(from start: CGFloat, to end: CGFloat) {
    let centre = NSPoint(x: 512, y: 512)
    let radius: CGFloat = 300, width: CGFloat = 36
    color(0x9C99B8).set()

    let arc = NSBezierPath()
    arc.appendArc(withCenter: centre, radius: radius, startAngle: start, endAngle: end, clockwise: true)
    arc.lineWidth = width
    arc.lineCapStyle = .round
    arc.stroke()

    let a = end * .pi / 180
    let tip = NSPoint(x: centre.x + radius * cos(a), y: centre.y + radius * sin(a))
    let along = NSPoint(x: sin(a), y: -cos(a))      // direction of travel
    let across = NSPoint(x: cos(a), y: sin(a))
    let length = width * 1.5, half = width * 1.25
    let head = NSBezierPath()
    head.move(to: NSPoint(x: tip.x + along.x * length, y: tip.y + along.y * length))
    head.line(to: NSPoint(x: tip.x + across.x * half, y: tip.y + across.y * half))
    head.line(to: NSPoint(x: tip.x - across.x * half, y: tip.y - across.y * half))
    head.close()
    head.lineJoinStyle = .round
    head.lineWidth = 16
    head.fill()
    head.stroke()
}

func render(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)   // draw in 1024-point space
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    // macOS icon grid: 824×824 rounded square centred in 1024.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    isolated {
        setShadow(.black.withAlphaComponent(0.3), blur: 24, dy: -10)
        color(0x15141F).setFill()
        tile.fill()
    }
    NSGradient(starting: color(0x34324A), ending: color(0x15141F))!.draw(in: tile, angle: -90)

    switchArrow(from: 118, to: 40)
    switchArrow(from: 298, to: 220)

    avatar(x: 390, y: 590, r: 180, from: 0x5FE0CF, to: 0x188C9C)
    avatar(x: 612, y: 420, r: 200, from: 0xFFB65C, to: 0xE4573D, ring: color(0x201F2D))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let png = render(size: px).representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}
print("Icon set written to \(outDir)")
