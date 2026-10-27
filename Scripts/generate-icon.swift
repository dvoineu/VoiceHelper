import AppKit

// Deterministic vector artwork rasterized by AppKit for the macOS iconset.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880), xRadius: 196, yRadius: 196)
        let gradient = NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.58, blue: 0.98, alpha: 1),
                                  ending: NSColor(srgbRed: 0.31, green: 0.20, blue: 0.84, alpha: 1))!
        gradient.draw(in: tile, angle: -55)
        NSColor.white.withAlphaComponent(0.11).setFill()
        NSBezierPath(roundedRect: NSRect(x: 190, y: 278, width: 644, height: 470), xRadius: 150, yRadius: 150).fill()
        NSColor.white.setStroke()
        let heights: [CGFloat] = [126, 242, 358, 242, 126]
        for (index, height) in heights.enumerated() {
            let x = CGFloat(304 + index * 104)
            let line = NSBezierPath()
            line.lineWidth = 52
            line.lineCapStyle = .round
            line.move(to: NSPoint(x: x, y: 512 - height / 2))
            line.line(to: NSPoint(x: x, y: 512 + height / 2))
            line.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
