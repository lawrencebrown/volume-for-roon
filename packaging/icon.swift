import AppKit

// Use the menu bar mark for the Finder icon.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(pixels) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        NSColor(white: 0.14, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                     xRadius: 185, yRadius: 185).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 215, y: 215, width: 594, height: 594)).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 360, weight: .bold),
            .foregroundColor: NSColor(white: 0.14, alpha: 1)
        ]
        let mark = "R" as NSString
        let bounds = mark.size(withAttributes: attributes)
        mark.draw(at: NSPoint(x: 512 - bounds.width / 2, y: 512 - bounds.height / 2), withAttributes: attributes)
        let suffix = scale == 2 ? "@2x" : ""
        let file = output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
    }
}
