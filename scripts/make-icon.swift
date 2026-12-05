// Draws the app icon and writes app/Resources/AppIcon.icns.
//
// Usage: swift scripts/make-icon.swift
//
// The artwork mirrors plugin/icon.svg — a Touch Bar pill with a status dot and
// a label — on a dark squircle, so the app, the menu bar, and the plugin market
// all read as the same product.

import Cocoa

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("app/Resources/AppIcon.iconset")
let output = root.appendingPathComponent("app/Resources/AppIcon.icns")

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Everything is laid out on the 36 pt grid of plugin/icon.svg, scaled by 1024/36.
let design: CGFloat = 36
let canvas: CGFloat = 1024

func draw() {
    let unit = canvas / design

    // Background squircle, with the usual macOS margin.
    let box = NSRect(x: 64, y: 64, width: 896, height: 896)
    let background = NSBezierPath(roundedRect: box, xRadius: 205, yRadius: 205)
    NSGradient(colors: [color(0x1C2233), color(0x0B0D14)])?.draw(in: background, angle: -80)
    color(0xFFFFFF, alpha: 0.06).setStroke()
    background.lineWidth = 3
    background.stroke()

    // Soft top highlight so the squircle reads as a surface, not a hole.
    if let highlight = NSGradient(colors: [color(0xFFFFFF, alpha: 0.10), color(0xFFFFFF, alpha: 0)]) {
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        highlight.draw(in: NSRect(x: 64, y: 512, width: 896, height: 448), angle: -90)
        NSGraphicsContext.restoreGraphicsState()
    }

    let pill = NSRect(
        x: 512 - (24 * unit) / 2,
        y: 512 - (13 * unit) / 2,
        width: 24 * unit,
        height: 13 * unit
    )
    let outline = NSBezierPath(roundedRect: pill, xRadius: 6.5 * unit, yRadius: 6.5 * unit)
    let accent = NSGradient(colors: [color(0x4D6BFE), color(0x8B5CF6)])

    // Gradient stroke: clip to the stroked path, then paint the gradient.
    if let context = NSGraphicsContext.current?.cgContext, let accent {
        context.saveGState()
        context.addPath(outline.cgPath)
        context.setLineWidth(2.2 * unit)
        context.replacePathWithStrokedPath()
        context.clip()
        accent.draw(in: pill.insetBy(dx: -4 * unit, dy: -4 * unit), angle: 0)
        context.restoreGState()
    }

    let dot = NSRect(
        x: 512 + (10.5 - 18 - 2.2) * unit,
        y: 512 - 2.2 * unit,
        width: 4.4 * unit,
        height: 4.4 * unit
    )
    let bar = NSRect(
        x: 512 + (15 - 18) * unit,
        y: 512 - 1.1 * unit,
        width: 7 * unit,
        height: 2.2 * unit
    )
    if let context = NSGraphicsContext.current?.cgContext, let accent {
        context.saveGState()
        context.addPath(NSBezierPath(ovalIn: dot).cgPath)
        context.addPath(NSBezierPath(roundedRect: bar, xRadius: 1.1 * unit, yRadius: 1.1 * unit).cgPath)
        context.clip()
        accent.draw(in: pill, angle: 0)
        context.restoreGState()
    }
}

func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for (name, pixels) in variants {
    guard let data = render(pixels: pixels) else {
        fatalError("cannot render \(name)")
    }
    try data.write(to: iconset.appendingPathComponent("\(name).png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fatalError("iconutil failed")
}
print("wrote \(output.path)")
