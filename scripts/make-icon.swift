// Draws the app icon: the head of a small gimbal camera on a dark rounded square.
// Usage: swift scripts/make-icon.swift <out.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 2 else { fatalError("usage: make-icon.swift out.png") }
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}
func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
func disc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
}

// The plate: macOS's icon grid, an 824pt square with 100pt margins.
let plate = box(100, 100, 824, 824, 185)
NSGradient(starting: rgb(0x2A2B31), ending: rgb(0x0F1013))!.draw(in: plate, angle: -90)
rgb(0x54555D).setStroke(); plate.lineWidth = 4; plate.stroke()

let body = NSGradient(starting: rgb(0xF2F0EA), ending: rgb(0xC9C6BE))!
let dark = rgb(0x17181B)

// Just the top of the camera: the head and its lens, held by the gimbal arm
// that comes up from below and round to the motor at its side.
let arm = NSBezierPath()
arm.move(to: NSPoint(x: 512, y: 100))
arm.line(to: NSPoint(x: 512, y: 250))
arm.line(to: NSPoint(x: 770, y: 250))
arm.line(to: NSPoint(x: 770, y: 560))
arm.lineWidth = 70; arm.lineJoinStyle = .round; arm.lineCapStyle = .butt
NSGraphicsContext.saveGraphicsState()
plate.addClip() // the arm runs off the bottom edge of the plate
rgb(0xA5A29A).setStroke(); arm.stroke()
NSGraphicsContext.restoreGraphicsState()
rgb(0xA5A29A).setFill(); disc(770, 560, 66).fill()
rgb(0x70757C).setFill(); disc(770, 560, 24).fill()

// Camera head with its lens.
body.draw(in: box(262, 372, 420, 376, 96), angle: -90)
dark.setFill(); disc(472, 560, 134).fill()
rgb(0x7358D6).setFill(); disc(472, 560, 88).fill()
rgb(0x2A243B).setFill(); disc(472, 560, 44).fill()
NSColor.white.withAlphaComponent(0.75).setFill(); disc(508, 596, 17).fill()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
