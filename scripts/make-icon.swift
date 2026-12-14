// Draws the app icon: the camera glyph in violet on a dark rounded square.
// Usage: swift scripts/make-icon.swift <glyph.svg> <out.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let glyph = NSImage(contentsOfFile: args[1]) else { fatalError("usage: make-icon.swift glyph.svg out.png") }
let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}
// macOS icon grid: an 824pt square with 100pt margins and continuous corners.
let plate = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: plate, xRadius: 185, yRadius: 185)
NSGradient(starting: rgb(0x24252B), ending: rgb(0x0F1013))!.draw(in: path, angle: -90)
rgb(0x54555D).setStroke(); path.lineWidth = 4; path.stroke()

// The glyph, tinted violet.
let box = NSRect(x: 252, y: 252, width: 520, height: 520)
let tinted = NSImage(size: box.size, flipped: false) { rect in
    glyph.draw(in: rect)
    rgb(0xB4A3ED).set()
    rect.fill(using: .sourceAtop)
    return true
}
tinted.draw(in: box)
NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
