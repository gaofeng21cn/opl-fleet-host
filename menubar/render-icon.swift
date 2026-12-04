import AppKit
import Foundation

// Renders a crisp OPL-style macOS squircle AppIcon directly to .png or .icns.
// When given a pre-composed OPL Liquid Glass PNG (transparent corners, 824/1024 squircle),
// preserves its exact geometry 1:1 without double-framing or shrinking.
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: render-icon <output.icns|output.png> [optional-source-image]\n", stderr)
    exit(1)
}

let outputPath = args[1]
let customImagePath = args.count >= 3 && !args[2].isEmpty ? args[2] : nil

func imageHasTransparentCorners(_ path: String?) -> Bool {
    guard let path, let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
    let w = cg.width, h = cg.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return false }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return buf[3] == 0 && buf[(w - 1) * 4 + 3] == 0 && buf[((h - 1) * w) * 4 + 3] == 0 && buf[(h * w - 1) * 4 + 3] == 0
}

let isPrecomposedSquircle = imageHasTransparentCorners(customImagePath)

func renderPng(pixelSize: Int, customPath: String?) -> Data {
    let size = CGFloat(pixelSize)
    let s = size / 1024.0

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setShouldAntialias(true)
    cg.setAllowsAntialiasing(true)
    ctx.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill(using: .copy)

    if isPrecomposedSquircle, let customPath, let srcImg = NSImage(contentsOfFile: customPath) {
        srcImg.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else {
            fputs("Failed to encode PNG\n", stderr)
            exit(1)
        }
        return png
    }

    let edge = size * (824.0 / 1024.0)
    let inset = (size - edge) / 2.0
    let iconRect = CGRect(x: inset, y: inset, width: edge, height: edge)
    let radius = edge * 0.225
    let squircle = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)

    cg.saveGState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.26)
    shadow.set()
    NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 1.0).setFill()
    squircle.fill()
    cg.restoreGState()

    cg.saveGState()
    squircle.addClip()

    if let customPath, let srcImg = NSImage(contentsOfFile: customPath) {
        srcImg.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    } else {
        let bgGrad = NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.07, green: 0.11, blue: 0.20, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.11, green: 0.16, blue: 0.28, alpha: 1.0), 0.55),
            (NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.14, alpha: 1.0), 1.0)
        )!
        bgGrad.draw(in: iconRect, angle: -45)
    }

    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG\n", stderr)
        exit(1)
    }
    return png
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

if outputPath.hasSuffix(".icns") {
    let entries: [(String, Int)] = [
        ("icp4", 16), ("icp5", 32), ("ic11", 32), ("icp6", 64), ("ic12", 64),
        ("ic07", 128), ("ic08", 256), ("ic13", 256), ("ic09", 512), ("ic14", 512), ("ic10", 1024),
    ]
    var cache: [Int: Data] = [:]
    var body = Data()
    for (fourcc, px) in entries {
        let png = cache[px] ?? {
            let d = renderPng(pixelSize: px, customPath: customImagePath)
            cache[px] = d
            return d
        }()
        body.append(contentsOf: fourcc.utf8)
        appendUInt32BE(&body, UInt32(8 + png.count))
        body.append(png)
    }
    var icns = Data()
    icns.append(contentsOf: "icns".utf8)
    appendUInt32BE(&icns, UInt32(8 + body.count))
    icns.append(body)
    try icns.write(to: URL(fileURLWithPath: outputPath))
} else {
    let png = renderPng(pixelSize: 1024, customPath: customImagePath)
    try png.write(to: URL(fileURLWithPath: outputPath))
}
