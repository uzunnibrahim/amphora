import AppKit
import Foundation

/// Turns a game's store art into an icon for its Desktop shortcut.
///
/// The art is a wide header, and an icon is square, so the header is laid on a
/// dark plate the same shape as every other icon on the Desktop rather than
/// cropped down to whatever fits.
public enum GameIcon {
    public struct IconError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Writes an `.icns` and returns it. Without art it still writes one: the
    /// game's initial on the plate, which is better than a generic stub.
    public static func makeICNS(from art: URL?, name: String, into directory: URL) throws -> URL {
        let source = art.flatMap { NSImage(contentsOf: $0) }
        let iconset = directory.appendingPathComponent("\(DesktopShortcut.slug(name)).iconset")
        try? FileManager.default.removeItem(at: iconset)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

        for base in [16, 32, 128, 256, 512] {
            for (size, suffix) in [(base, ""), (base * 2, "@2x")] {
                let data = try render(source, name: name, size: size)
                try data.write(to: iconset.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
            }
        }

        let output = directory.appendingPathComponent("\(DesktopShortcut.slug(name)).icns")
        let iconutil = Process()
        iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
        try iconutil.run()
        iconutil.waitUntilExit()
        try? FileManager.default.removeItem(at: iconset)
        guard iconutil.terminationStatus == 0 else {
            throw IconError("could not build an icon for \(name)")
        }
        return output
    }

    private static func render(_ source: NSImage?, name: String, size: Int) throws -> Data {
        let side = CGFloat(size)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw IconError("no drawing context")
        }
        let inset = side * 0.0625
        let plate = CGPath(roundedRect: CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2),
                           cornerWidth: side * 0.195, cornerHeight: side * 0.195, transform: nil)
        context.saveGState()
        context.addPath(plate)
        context.clip()
        let dark = CGGradient(colorsSpace: space,
                              colors: [CGColor(red: 0.16, green: 0.24, blue: 0.21, alpha: 1),
                                       CGColor(red: 0.05, green: 0.09, blue: 0.08, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        context.drawLinearGradient(dark, start: CGPoint(x: 0, y: side), end: CGPoint(x: 0, y: 0), options: [])

        if let source, let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            // The header, as wide as the plate allows, centred.
            let width = side - inset * 2.8
            let height = width * CGFloat(cg.height) / CGFloat(cg.width)
            let frame = CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height)
            context.saveGState()
            context.addPath(CGPath(roundedRect: frame, cornerWidth: side * 0.03, cornerHeight: side * 0.03,
                                   transform: nil))
            context.clip()
            context.draw(cg, in: frame)
            context.restoreGState()
        } else if let initial = name.first.map(String.init) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: side * 0.46, weight: .semibold),
                .foregroundColor: NSColor(calibratedRed: 0.95, green: 0.84, blue: 0.64, alpha: 1),
            ]
            let text = NSAttributedString(string: initial.uppercased(), attributes: attributes)
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            context.textPosition = CGPoint(x: (side - bounds.width) / 2 - bounds.minX,
                                           y: (side - bounds.height) / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
        context.restoreGState()

        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw IconError("could not draw the icon")
        }
        return data
    }
}
