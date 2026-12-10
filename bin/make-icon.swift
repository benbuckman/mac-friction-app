// Draws Friction's app icon, a half-dimmed disc on a warm tile, at every size macOS asks for,
// and writes the set to Sources/Assets.xcassets/AppIcon.appiconset. Run from the repo root:
//   swift bin/make-icon.swift
// The PNGs are committed, so this only needs running again when the design changes.
import AppKit

let folder = URL(fileURLWithPath: "Sources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let size = CGFloat(pixels)

    // The tile: macOS's rounded square, inset 10% on each side.
    let tile = CGRect(x: size * 0.1, y: size * 0.1, width: size * 0.8, height: size * 0.8)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    let top = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.25, alpha: 1)
    let bottom = NSColor(calibratedRed: 0.93, green: 0.26, blue: 0.21, alpha: 1)
    NSGradient(starting: top, ending: bottom)!.draw(in: tilePath, angle: -90)

    // The disc: white, with its right half dimmed.
    let disc = NSBezierPath(ovalIn: tile.insetBy(dx: tile.width * 0.2, dy: tile.width * 0.2))
    NSColor.white.setFill()
    disc.fill()
    disc.addClip()
    NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.20, alpha: 0.85).setFill()
    NSRect(x: tile.midX, y: tile.minY, width: tile.width, height: tile.height).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// macOS wants 16, 32, 128, 256, and 512 points, each at 1x and 2x.
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! draw(pixels: points * scale).write(to: folder.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appendingPathComponent("Contents.json"))
try! JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(images.count) images to \(folder.path)")
