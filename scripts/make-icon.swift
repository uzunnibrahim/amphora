// Draws Amphora's icon and writes dist/Amphora.iconset plus the .icns beside it.
// Run with: swift scripts/make-icon.swift [output.icns]
//
// The mark is the vessel the project is named after: a clay amphora, drawn as
// vectors so every size is rendered rather than resampled.
import AppKit
import CoreGraphics
import Foundation

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Sources/AmphoraApp/Resources/Amphora.icns"

/// The amphora, in a 1024-unit square: flared rim, narrow neck, two handles
/// from neck to shoulder, and a body that tapers to the point these jars stood
/// on. Each piece is returned separately: they overlap, and filling one path
/// with mixed winding would punch holes where a handle meets the neck.
func amphoraPieces() -> [CGPath] {
    let body = CGMutablePath()
    body.move(to: CGPoint(x: 478, y: 330))                                  // left of the neck
    body.addCurve(to: CGPoint(x: 330, y: 476),
                  control1: CGPoint(x: 424, y: 348), control2: CGPoint(x: 350, y: 400))
    body.addCurve(to: CGPoint(x: 302, y: 600),
                  control1: CGPoint(x: 310, y: 520), control2: CGPoint(x: 300, y: 560))
    body.addCurve(to: CGPoint(x: 512, y: 902),
                  control1: CGPoint(x: 306, y: 706), control2: CGPoint(x: 412, y: 822))
    body.addCurve(to: CGPoint(x: 722, y: 600),
                  control1: CGPoint(x: 612, y: 822), control2: CGPoint(x: 718, y: 706))
    body.addCurve(to: CGPoint(x: 694, y: 476),
                  control1: CGPoint(x: 724, y: 560), control2: CGPoint(x: 714, y: 520))
    body.addCurve(to: CGPoint(x: 546, y: 330),
                  control1: CGPoint(x: 674, y: 400), control2: CGPoint(x: 600, y: 348))
    body.closeSubpath()

    let neck = CGMutablePath()                                              // tall enough to read at 16 points
    neck.move(to: CGPoint(x: 470, y: 180))
    neck.addLine(to: CGPoint(x: 554, y: 180))
    neck.addLine(to: CGPoint(x: 546, y: 340))
    neck.addLine(to: CGPoint(x: 478, y: 340))
    neck.closeSubpath()

    let rim = CGMutablePath()                                               // flared, like a poured lip
    rim.move(to: CGPoint(x: 418, y: 128))
    rim.addLine(to: CGPoint(x: 606, y: 128))
    rim.addLine(to: CGPoint(x: 568, y: 188))
    rim.addLine(to: CGPoint(x: 456, y: 188))
    rim.closeSubpath()

    let handle = CGMutablePath()                                            // neck out and down to the shoulder
    handle.move(to: CGPoint(x: 478, y: 248))
    handle.addCurve(to: CGPoint(x: 352, y: 452),
                    control1: CGPoint(x: 372, y: 256), control2: CGPoint(x: 330, y: 356))
    let left = handle.copy(strokingWithWidth: 42, lineCap: .round, lineJoin: .round, miterLimit: 10)
    var mirror = CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -1024, y: 0)
    let right = left.copy(using: &mirror) ?? left

    return [left, right, body, neck, rim]
}

func render(size: Int) -> Data {
    let scale = CGFloat(size) / 1024
    let colourSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colourSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("no context")
    }
    // Top-left origin, so the path reads the way it is written.
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)

    // The rounded square macOS expects, in slate.
    let plate = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896),
                       cornerWidth: 200, cornerHeight: 200, transform: nil)
    context.saveGState()
    context.addPath(plate)
    context.clip()
    let slate = CGGradient(colorsSpace: colourSpace,
                           colors: [CGColor(red: 0.16, green: 0.21, blue: 0.28, alpha: 1),
                                    CGColor(red: 0.07, green: 0.10, blue: 0.14, alpha: 1)] as CFArray,
                           locations: [0, 1])!
    context.drawLinearGradient(slate, start: CGPoint(x: 0, y: 64), end: CGPoint(x: 0, y: 960), options: [])
    context.restoreGState()

    // The vessel, in fired clay. One piece at a time, each clipped to itself,
    // so where they overlap the same gradient is simply drawn twice.
    let clay = CGGradient(colorsSpace: colourSpace,
                          colors: [CGColor(red: 0.96, green: 0.80, blue: 0.64, alpha: 1),
                                   CGColor(red: 0.78, green: 0.42, blue: 0.24, alpha: 1)] as CFArray,
                          locations: [0, 1])!
    for piece in amphoraPieces() {
        context.saveGState()
        context.addPath(piece)
        context.clip()
        context.drawLinearGradient(clay, start: CGPoint(x: 0, y: 140), end: CGPoint(x: 0, y: 900), options: [])
        context.restoreGState()
    }

    guard let image = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fatalError("no image")
    }
    return data
}

let iconset = URL(fileURLWithPath: "dist/Amphora.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let output = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
print(iconutil.terminationStatus == 0 ? "wrote \(output.path)" : "iconutil failed")
