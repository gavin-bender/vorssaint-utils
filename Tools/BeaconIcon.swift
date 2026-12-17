// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

let iconset = URL(fileURLWithPath: CommandLine.arguments[1])
let resources = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ pixels: Int, template: Bool = false) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 100
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    if !template {
        let plate = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
        NSGradient(starting: .systemIndigo, ending: .systemTeal)!.draw(in: plate, angle: 58)
    }
    (template ? NSColor.black : .white).setStroke()
    let lens = NSBezierPath(ovalIn: NSRect(x: 23, y: 33, width: 44, height: 44))
    lens.move(to: NSPoint(x: 62, y: 38))
    lens.line(to: NSPoint(x: 78, y: 22))
    lens.lineWidth = template ? 10 : 7
    lens.lineCapStyle = .round
    lens.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for factor in [1, 2] {
    let suffix = factor == 1 ? "" : "@2x"
    for side in [16, 32, 128, 256, 512] {
        try render(side * factor).write(to: iconset.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
    try render(18 * factor, template: true).write(to: resources.appendingPathComponent("MenuBarIcon\(suffix).png"))
}
try render(128, template: true).write(to: resources.appendingPathComponent("BrandMark.png"))
