// Draws the 1024 px app icon: swift scripts/make-icon.swift out.png
// The gauge is drawn here rather than taken from SF Symbols, which Apple doesn't allow in app icons.
import AppKit

let canvas: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas), pixelsHigh: Int(canvas), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let teal = NSColor(srgbRed: 0.05, green: 0.36, blue: 0.33, alpha: 1)

// macOS icon grid: an 824 pt rounded square centred on the 1024 canvas.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
teal.setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

NSGradient(colors: [NSColor(srgbRed: 0.05, green: 0.38, blue: 0.35, alpha: 1),
                    NSColor(srgbRed: 0.16, green: 0.62, blue: 0.48, alpha: 1),
                    NSColor(srgbRed: 0.42, green: 0.85, blue: 0.62, alpha: 1)])!
    .draw(in: shape, angle: 75)

NSGraphicsContext.saveGraphicsState()
shape.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// An open dial: a faint track, the filled part up to the needle, and the needle settled low.
let center = NSPoint(x: 512, y: 478)
let radius: CGFloat = 262
let start: CGFloat = 218, end: CGFloat = -38, reading: CGFloat = 128

func arc(from: CGFloat, to: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true)
    path.lineWidth = 74
    path.lineCapStyle = .round
    return path
}

NSColor.white.withAlphaComponent(0.3).setStroke()
arc(from: start, to: end).stroke()
NSColor.white.setStroke()
arc(from: start, to: reading).stroke()

func point(_ angle: CGFloat, _ distance: CGFloat) -> NSPoint {
    let radians = angle * .pi / 180
    return NSPoint(x: center.x + cos(radians) * distance, y: center.y + sin(radians) * distance)
}

let needle = NSBezierPath()
needle.move(to: point(reading + 90, 38))
needle.line(to: point(reading, 176))
needle.line(to: point(reading - 90, 38))
needle.close()
needle.lineJoinStyle = .round
needle.lineWidth = 28
NSColor.white.set()
needle.fill()
needle.stroke()

NSBezierPath(ovalIn: NSRect(x: center.x - 52, y: center.y - 52, width: 104, height: 104)).fill()
teal.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36)).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
