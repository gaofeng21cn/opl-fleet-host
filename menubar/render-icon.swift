import AppKit
import Foundation

// Renders a crisp OPL-style macOS squircle AppIcon directly to .png or .icns.
// Usage: render-icon <output.icns|output.png> [optional-custom-image-path]
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: render-icon <output.icns|output.png> [optional-source-image]\n", stderr)
    exit(1)
}

let outputPath = args[1]
let customImagePath = args.count >= 3 && !args[2].isEmpty ? args[2] : nil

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

    // macOS optical safe-area squircle (82% canvas, corner radius ~22.5% of edge)
    let edge = size * 0.82
    let inset = (size - edge) / 2.0
    let iconRect = CGRect(x: inset, y: inset, width: edge, height: edge)
    let radius = edge * 0.225
    let squircle = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)

    // Subtle drop shadow
    cg.saveGState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -18 * s)
    shadow.shadowBlurRadius = 36 * s
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.42)
    shadow.set()
    NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.16, alpha: 1.0).setFill()
    squircle.fill()
    cg.restoreGState()

    // Clip to squircle
    cg.saveGState()
    squircle.addClip()

    if let customPath, let srcImg = NSImage(contentsOfFile: customPath) {
        srcImg.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    } else {
        // 1. OPL signature deep midnight slate-navy gradient
        let bgGrad = NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.07, green: 0.11, blue: 0.20, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.11, green: 0.16, blue: 0.28, alpha: 1.0), 0.55),
            (NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.14, alpha: 1.0), 1.0)
        )!
        bgGrad.draw(in: iconRect, angle: -45)

        // 2. Soft ambient cyan glow
        let glow = NSGradient(
            starting: NSColor(calibratedRed: 0.24, green: 0.62, blue: 0.98, alpha: 0.28),
            ending: NSColor(calibratedRed: 0.24, green: 0.62, blue: 0.98, alpha: 0.0)
        )!
        glow.draw(
            fromCenter: NSPoint(x: size * 0.5, y: size * 0.54),
            radius: 0,
            toCenter: NSPoint(x: size * 0.5, y: size * 0.54),
            radius: edge * 0.48,
            options: []
        )

        // 3. Interlocking orbital bridge rings
        let cx = size / 2.0
        let cy = size / 2.0
        for (angleDeg, strokeColor, lineWidth) in [
            (36.0, NSColor(calibratedRed: 0.30, green: 0.64, blue: 1.0, alpha: 0.85), CGFloat(34) * s),
            (-36.0, NSColor(calibratedRed: 0.72, green: 0.92, blue: 1.0, alpha: 0.92), CGFloat(34) * s),
        ] {
            cg.saveGState()
            cg.translateBy(x: cx, y: cy)
            cg.rotate(by: CGFloat(angleDeg) * .pi / 180.0)
            let ringRect = CGRect(x: -225 * s, y: -128 * s, width: 450 * s, height: 256 * s)
            let ring = NSBezierPath(ovalIn: ringRect)
            ring.lineWidth = max(1.0, lineWidth)
            strokeColor.setStroke()
            ring.stroke()
            cg.restoreGState()
        }

        // 4. Center four-point Gemini star spark
        let star = NSBezierPath()
        let outerR: CGFloat = 248 * s
        let ctrlR: CGFloat = 46 * s
        star.move(to: NSPoint(x: cx, y: cy + outerR))
        star.curve(to: NSPoint(x: cx + outerR, y: cy),
                   controlPoint1: NSPoint(x: cx + ctrlR, y: cy + ctrlR),
                   controlPoint2: NSPoint(x: cx + ctrlR, y: cy + ctrlR))
        star.curve(to: NSPoint(x: cx, y: cy - outerR),
                   controlPoint1: NSPoint(x: cx + ctrlR, y: cy - ctrlR),
                   controlPoint2: NSPoint(x: cx + ctrlR, y: cy - ctrlR))
        star.curve(to: NSPoint(x: cx - outerR, y: cy),
                   controlPoint1: NSPoint(x: cx - ctrlR, y: cy - ctrlR),
                   controlPoint2: NSPoint(x: cx - ctrlR, y: cy - ctrlR))
        star.curve(to: NSPoint(x: cx, y: cy + outerR),
                   controlPoint1: NSPoint(x: cx - ctrlR, y: cy + ctrlR),
                   controlPoint2: NSPoint(x: cx - ctrlR, y: cy + ctrlR))
        star.close()

        let starGrad = NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.92, green: 0.98, blue: 1.0, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.36, green: 0.80, blue: 1.0, alpha: 1.0), 0.5),
            (NSColor(calibratedRed: 0.22, green: 0.45, blue: 0.96, alpha: 1.0), 1.0)
        )!
        starGrad.draw(in: star, angle: -45)

        // Subtle crisp inner highlight rim
        let rimInset = max(1.0, 5.0 * s)
        let innerRect = iconRect.insetBy(dx: rimInset, dy: rimInset)
        let innerRim = NSBezierPath(roundedRect: innerRect, xRadius: max(1.0, radius - rimInset), yRadius: max(1.0, radius - rimInset))
        innerRim.lineWidth = max(1.0, 4.0 * s)
        NSColor(calibratedWhite: 1.0, alpha: 0.16).setStroke()
        innerRim.stroke()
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
        ("icp4", 16),
        ("icp5", 32),
        ("ic11", 32),
        ("icp6", 64),
        ("ic12", 64),
        ("ic07", 128),
        ("ic08", 256),
        ("ic13", 256),
        ("ic09", 512),
        ("ic14", 512),
        ("ic10", 1024),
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
