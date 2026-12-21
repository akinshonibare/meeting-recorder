// Draws the Meeting Recorder app icon: two people and sound waves (like the menu bar icon) with a
// red recording dot, on a rounded square in macOS's icon grid.
//
//   swift app/icon/make_icon.swift out.png        (1024 x 1024 PNG)
//
// install.sh turns that into AppIcon.icns. Drawn with plain shapes: Apple's SF Symbols may not be
// used in app icons.

import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// The tile: 824 pt square with a soft shadow, as in Apple's macOS icon template.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 24
shadow.set()
color(0x2A1F8F).setFill()
tilePath.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
tilePath.addClip()
NSGradient(colors: [color(0x7B86FF), color(0x4B3BE0), color(0x24186F)],
           atLocations: [0, 0.5, 1], colorSpace: .sRGB)!.draw(in: tile, angle: -65)
// A faint glow from the top, for depth.
NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
NSGraphicsContext.restoreGraphicsState()

/// A person: a round head over rounded shoulders cut flat at `floor`.
func person(headCenter c: NSPoint, headRadius r: CGFloat, shoulderWidth w: CGFloat, floor: CGFloat) -> NSBezierPath {
    let p = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    let top = c.y - r * 1.25
    let body = NSBezierPath()
    body.move(to: NSPoint(x: c.x - w / 2, y: floor))
    body.line(to: NSPoint(x: c.x - w / 2, y: top - w * 0.42))
    body.curve(to: NSPoint(x: c.x, y: top),
               controlPoint1: NSPoint(x: c.x - w / 2, y: top - w * 0.12),
               controlPoint2: NSPoint(x: c.x - w * 0.3, y: top))
    body.curve(to: NSPoint(x: c.x + w / 2, y: top - w * 0.42),
               controlPoint1: NSPoint(x: c.x + w * 0.3, y: top),
               controlPoint2: NSPoint(x: c.x + w / 2, y: top - w * 0.12))
    body.line(to: NSPoint(x: c.x + w / 2, y: floor))
    body.close()
    p.append(body)
    return p
}

NSGraphicsContext.saveGraphicsState()
tilePath.addClip()
let floor: CGFloat = 40  // below the tile: the figures run off its bottom edge

// The person behind, lighter.
let back = person(headCenter: NSPoint(x: 305, y: 530), headRadius: 80, shoulderWidth: 260, floor: floor)
NSColor.white.withAlphaComponent(0.55).setFill()
back.fill()

// The person in front, with a gap cut around them so the two read as separate figures.
let front = person(headCenter: NSPoint(x: 445, y: 480), headRadius: 100, shoulderWidth: 330, floor: floor)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current?.compositingOperation = .clear
front.lineWidth = 36
front.stroke()
NSGraphicsContext.restoreGraphicsState()
// The cut also cleared the tile; paint the tile back under the cut, then the person.
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current?.compositingOperation = .destinationOver
NSGradient(colors: [color(0x7B86FF), color(0x4B3BE0), color(0x24186F)],
           atLocations: [0, 0.5, 1], colorSpace: .sRGB)!.draw(in: tile, angle: -65)
NSGraphicsContext.restoreGraphicsState()
NSColor.white.setFill()
front.fill()

// Sound waves coming from the front person.
let center = NSPoint(x: 445, y: 480)
for (i, radius) in [170.0, 238.0, 306.0].enumerated() {
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: radius, startAngle: -30, endAngle: 30)
    arc.lineWidth = 34
    arc.lineCapStyle = .round
    NSColor.white.withAlphaComponent([1.0, 0.78, 0.5][i]).setStroke()
    arc.stroke()
}
NSGraphicsContext.restoreGraphicsState()

// Recording dot, top right.
let dot = NSRect(x: 735, y: 735, width: 110, height: 110)
NSColor.white.setFill()
NSBezierPath(ovalIn: dot.insetBy(dx: -14, dy: -14)).fill()
color(0xFF3B30).setFill()
NSBezierPath(ovalIn: dot).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print(out)
