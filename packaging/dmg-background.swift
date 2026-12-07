// Draws the disk image window's background at 1x and 2x: an arrow from the app to
// Applications and one line of instruction. Usage: swift dmg-background.swift <dir>
import AppKit

let size = NSSize(width: 600, height: 380)
// Icon centres; release.sh places the icons at the same points.
let appCentre = NSPoint(x: 150, y: 170)
let applicationsCentre = NSPoint(x: 450, y: 170)

func draw(scale: CGFloat, to url: URL) throws {
    let pixels = NSSize(width: size.width * scale, height: size.height * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    NSColor(white: 0.965, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()

    // Finder's y axis runs down; AppKit's runs up.
    let y = size.height - appCentre.y
    let arrow = NSBezierPath()
    let start = appCentre.x + 92, end = applicationsCentre.x - 92
    arrow.move(to: NSPoint(x: start, y: y))
    arrow.line(to: NSPoint(x: end - 4, y: y))
    arrow.lineWidth = 3
    arrow.lineCapStyle = .round
    NSColor(white: 0.62, alpha: 1).setStroke()
    arrow.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: end - 14, y: y + 10))
    head.line(to: NSPoint(x: end, y: y))
    head.line(to: NSPoint(x: end - 14, y: y - 10))
    head.lineWidth = 3
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let text = "Drag Volume for Roon into Applications" as NSString
    text.draw(in: NSRect(x: 0, y: 52, width: size.width, height: 24), withAttributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(white: 0.42, alpha: 1),
        .paragraphStyle: paragraph,
    ])

    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url)
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try draw(scale: 1, to: dir.appendingPathComponent("background.png"))
try draw(scale: 2, to: dir.appendingPathComponent("background@2x.png"))
