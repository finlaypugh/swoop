// Draws Swoop's icon into an .iconset folder. Run by scripts/package.sh: swift scripts/icon.swift <folder>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let side = CGFloat(pixels)
    let square = NSRect(x: side * 0.1, y: side * 0.1, width: side * 0.8, height: side * 0.8)
    NSGradient(
        starting: NSColor(red: 0.36, green: 0.55, blue: 1, alpha: 1),
        ending: NSColor(red: 0.29, green: 0.2, blue: 0.82, alpha: 1)
    )!.draw(in: NSBezierPath(roundedRect: square, xRadius: side * 0.18, yRadius: side * 0.18), angle: -90)
    // A pointer that leaves two streaks behind it.
    let pointer = NSBezierPath()
    let points: [(CGFloat, CGFloat)] = [(0.44, 0.68), (0.76, 0.54), (0.62, 0.49), (0.57, 0.35)]
    pointer.move(to: NSPoint(x: side * points[0].0, y: side * points[0].1))
    for point in points.dropFirst() { pointer.line(to: NSPoint(x: side * point.0, y: side * point.1)) }
    pointer.close()
    NSColor.white.setFill()
    pointer.fill()
    NSColor.white.withAlphaComponent(0.7).setStroke()
    for offset in [CGFloat(0), 0.1] {
        let streak = NSBezierPath()
        streak.lineWidth = side * 0.035
        streak.lineCapStyle = .round
        streak.move(to: NSPoint(x: side * (0.22 + offset), y: side * (0.42 - offset)))
        streak.line(to: NSPoint(x: side * (0.36 + offset), y: side * (0.52 - offset)))
        streak.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(pixels: size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(pixels: size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
