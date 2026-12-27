// Draws the background of the disk image: an arrow of running paint, on the logo's grid and in its blues.
// Usage: swift scripts/dmg-background.swift <output.png> <scale>
import AppKit

let size = NSSize(width: 640, height: 400), scale = Double(CommandLine.arguments[2])!
let arrow = [
    ("..........X.....", 0xFFFFFF),
    ("..........XX....", 0xFFFFFF),
    ("..........XXX...", 0xF0FDFF),
    ("XXXXXXXXXXXXXX..", 0xD7FFFF),
    ("XXXXXXXXXXXXXXX.", 0xB4F2FF),
    ("XXXXXXXXXXXXXX..", 0x8FE4FF),
    ("X.XX..X...XXX...", 0x6BD2FF),
    ("X..X..X...XX....", 0x4ABCFF),
    ("...X..X...XX....", 0x35A9FF),
    ("...X......X.....", 0x2798FB),
    ("..........X.....", 0x1787F2),
]
func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    .retagging(with: .sRGB)!
rep.size = size
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
// The Finder writes the names in black or white, depending on the appearance. Both are readable on this blue.
color(0x0074E8).setFill()
NSRect(origin: .zero, size: size).fill()
let cell = 10.0, left = 245.0, top = 135.0
for (y, (line, hex)) in arrow.enumerated() {
    color(hex).setFill()
    for (x, c) in line.enumerated() where c == "X" {
        NSRect(x: left + Double(x) * cell, y: size.height - top - Double(y + 1) * cell, width: cell, height: cell).fill()
    }
}
let text = NSAttributedString(string: "Drag MacMTP into the Applications folder", attributes: [
    .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white,
])
text.draw(at: NSPoint(x: (size.width - text.size().width) / 2, y: 48))
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
