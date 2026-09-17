// Draws Amphora's icon and writes dist/Amphora.iconset plus the .icns beside it.
// Run with: swift scripts/make-icon.swift [output.icns]
//
// A camp in the woods at night: a pine ridge, a lit tent, a fire, and two stars
// side by side over the trees. Drawn as vectors so every size macOS asks for is
// rendered rather than resampled, and built from few enough shapes that it still
// reads as a camp at 16 points.
import AppKit
import CoreGraphics
import Foundation

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Sources/AmphoraApp/Resources/Amphora.icns"

// Everything is laid out in a 1024-unit square with the origin at the top left,
// so the numbers read the way the picture does: smaller y is higher up.
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let skyTop = rgb(54, 112, 93)
let skyBottom = rgb(11, 30, 25)
let ridgeFar = rgb(20, 55, 45)
let ridgeNear = rgb(9, 26, 21)
let pineFar = rgb(26, 66, 54)
let pineNear = rgb(8, 22, 18)
let moonColour = rgb(240, 228, 198)
let starColour = rgb(233, 226, 205)
let canvasLit = rgb(243, 214, 160)
let canvasShade = rgb(206, 160, 96)
let emberHot = rgb(255, 214, 130)
let emberCool = rgb(226, 122, 52)

/// A fir: a stack of triangles that narrow towards the top, on a short trunk.
/// Tiers overlap, so the silhouette stays solid when it is 6 pixels tall.
func pine(x: CGFloat, base: CGFloat, height: CGFloat, width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addRect(CGRect(x: x - width * 0.07, y: base - height * 0.1, width: width * 0.14, height: height * 0.16))
    let tiers = 3
    for tier in 0..<tiers {
        let t = CGFloat(tier) / CGFloat(tiers)
        let tierTop = base - height + height * 0.62 * t
        let tierBase = tierTop + height * 0.46
        let half = width * 0.5 * (1 - t * 0.42)
        path.move(to: CGPoint(x: x, y: tierTop))
        path.addLine(to: CGPoint(x: x + half, y: tierBase))
        path.addLine(to: CGPoint(x: x - half, y: tierBase))
        path.closeSubpath()
    }
    return path
}

/// The ridge the trees stand on: one soft rise, so the ground is not a rule.
func ridge(crest: CGFloat, lift: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: crest + lift))
    path.addCurve(to: CGPoint(x: 512, y: crest),
                  control1: CGPoint(x: 160, y: crest + lift * 0.6), control2: CGPoint(x: 330, y: crest - lift * 0.2))
    path.addCurve(to: CGPoint(x: 1024, y: crest + lift * 0.8),
                  control1: CGPoint(x: 700, y: crest + lift * 0.2), control2: CGPoint(x: 880, y: crest + lift))
    path.addLine(to: CGPoint(x: 1024, y: 1024))
    path.addLine(to: CGPoint(x: 0, y: 1024))
    path.closeSubpath()
    return path
}

/// The tent, as an A-frame seen head on: the canvas, and the dark doorway that
/// tells you someone is inside.
func tent(centre: CGFloat, base: CGFloat, height: CGFloat, half: CGFloat) -> (canvas: CGPath, door: CGPath) {
    let canvas = CGMutablePath()
    canvas.move(to: CGPoint(x: centre, y: base - height))
    canvas.addLine(to: CGPoint(x: centre + half, y: base))
    canvas.addLine(to: CGPoint(x: centre + half * 0.72, y: base))
    canvas.addLine(to: CGPoint(x: centre, y: base - height * 0.72))
    canvas.addLine(to: CGPoint(x: centre - half * 0.72, y: base))
    canvas.addLine(to: CGPoint(x: centre - half, y: base))
    canvas.closeSubpath()

    let door = CGMutablePath()
    door.move(to: CGPoint(x: centre, y: base - height * 0.78))
    door.addLine(to: CGPoint(x: centre + half * 0.6, y: base))
    door.addLine(to: CGPoint(x: centre - half * 0.6, y: base))
    door.closeSubpath()
    return (canvas, door)
}

func render(size: Int) -> Data {
    let scale = CGFloat(size) / 1024
    let space = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("no context")
    }
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)
    context.setShouldAntialias(true)

    // The rounded square macOS expects. Everything after this is clipped to it.
    let plate = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896),
                       cornerWidth: 200, cornerHeight: 200, transform: nil)
    context.saveGState()
    context.addPath(plate)
    context.clip()

    let sky = CGGradient(colorsSpace: space, colors: [skyTop, skyBottom] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 64), end: CGPoint(x: 0, y: 960), options: [])

    func fill(_ path: CGPath, _ colour: CGColor) {
        context.addPath(path)
        context.setFillColor(colour)
        context.fillPath()
    }

    // The moon, high and to the right where it does not crowd the trees.
    context.setFillColor(moonColour)
    context.fillEllipse(in: CGRect(x: 676, y: 176, width: 132, height: 132))

    // Two stars, side by side. Two, not a scattering: the icon is for someone
    // who camps with his wife.
    context.setFillColor(starColour)
    context.fillEllipse(in: CGRect(x: 300, y: 214, width: 34, height: 34))
    context.fillEllipse(in: CGRect(x: 372, y: 272, width: 24, height: 24))

    // The far ridge and the trees on it, both lighter, so the near ones read.
    fill(ridge(crest: 606, lift: 46), ridgeFar)
    fill(pine(x: 168, base: 630, height: 250, width: 150), pineFar)
    fill(pine(x: 300, base: 646, height: 190, width: 116), pineFar)
    fill(pine(x: 836, base: 636, height: 220, width: 136), pineFar)

    // The near ridge, the ground the camp is pitched on.
    fill(ridge(crest: 742, lift: 54), ridgeNear)
    fill(pine(x: 120, base: 790, height: 330, width: 196), pineNear)
    fill(pine(x: 252, base: 818, height: 244, width: 146), pineNear)
    fill(pine(x: 902, base: 800, height: 300, width: 182), pineNear)

    // The fire's glow, under everything it lights.
    let glow = CGGradient(colorsSpace: space,
                          colors: [rgb(255, 176, 96, 0.55), rgb(255, 176, 96, 0)] as CFArray,
                          locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 672, y: 806), startRadius: 0,
                               endCenter: CGPoint(x: 672, y: 806), endRadius: 250, options: [])

    // The tent.
    let shelter = tent(centre: 430, base: 836, height: 300, half: 206)
    context.saveGState()
    context.addPath(shelter.canvas)
    context.clip()
    let canvas = CGGradient(colorsSpace: space, colors: [canvasLit, canvasShade] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(canvas, start: CGPoint(x: 0, y: 560), end: CGPoint(x: 0, y: 840), options: [])
    context.restoreGState()
    fill(shelter.door, rgb(58, 34, 22))

    // The fire: two flames, the hotter one inside.
    let outer = CGMutablePath()
    outer.move(to: CGPoint(x: 672, y: 704))
    outer.addCurve(to: CGPoint(x: 736, y: 828),
                   control1: CGPoint(x: 716, y: 748), control2: CGPoint(x: 736, y: 784))
    outer.addCurve(to: CGPoint(x: 608, y: 828),
                   control1: CGPoint(x: 736, y: 884), control2: CGPoint(x: 608, y: 884))
    outer.addCurve(to: CGPoint(x: 672, y: 704),
                   control1: CGPoint(x: 608, y: 782), control2: CGPoint(x: 630, y: 748))
    outer.closeSubpath()
    fill(outer, emberCool)

    let inner = CGMutablePath()
    inner.move(to: CGPoint(x: 672, y: 762))
    inner.addCurve(to: CGPoint(x: 706, y: 830),
                   control1: CGPoint(x: 696, y: 786), control2: CGPoint(x: 706, y: 806))
    inner.addCurve(to: CGPoint(x: 638, y: 830),
                   control1: CGPoint(x: 706, y: 860), control2: CGPoint(x: 638, y: 860))
    inner.addCurve(to: CGPoint(x: 672, y: 762),
                   control1: CGPoint(x: 638, y: 806), control2: CGPoint(x: 650, y: 786))
    inner.closeSubpath()
    fill(inner, emberHot)

    context.restoreGState()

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
