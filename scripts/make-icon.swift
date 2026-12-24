// Draws the app icon set: the broom on the app's purple tile.
// Usage: swift scripts/make-icon.swift <broom.png> <output.iconset>

import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let broom = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write(Data("uso: make-icon.swift <vassoura.png> <saida.iconset>\n".utf8))
    exit(1)
}
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high

    // The macOS icon grid: an 824 point tile centred in 1024.
    let scale = CGFloat(pixels) / 1024
    let tile = NSRect(x: 100 * scale, y: 100 * scale, width: 824 * scale, height: 824 * scale)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * scale, yRadius: 185 * scale)
    NSGradient(
        starting: NSColor(red: 0.15, green: 0.06, blue: 0.36, alpha: 1),
        ending: NSColor(red: 0.42, green: 0.20, blue: 0.84, alpha: 1))!
        .draw(in: shape, angle: 90)
    shape.addClip()
    // The artwork has a wide empty margin of its own.
    broom.draw(in: tile.insetBy(dx: -70 * scale, dy: -70 * scale))

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for side in [16, 32, 128, 256, 512] {
    try draw(pixels: side).write(to: output.appendingPathComponent("icon_\(side)x\(side).png"))
    try draw(pixels: side * 2).write(to: output.appendingPathComponent("icon_\(side)x\(side)@2x.png"))
}
