import AppKit
import Foundation
import Testing
@testable import AmphoraKit

@Suite("A game on the Desktop")
struct DesktopShortcutTests {
    private let fm = FileManager.default

    private func desktop() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("amphora-desktop-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func writesABundleThatRunsTheGivenCommand() throws {
        let desk = try desktop()
        defer { try? fm.removeItem(at: desk) }
        let icon = desk.appendingPathComponent("icon.icns")
        fm.createFile(atPath: icon.path, contents: Data("icns".utf8))

        let bundle = try DesktopShortcut.make(
            name: "The Witcher 3: Wild Hunt",
            arguments: ["launch", "the-witcher-3-wild-hunt", "--bottle", "Steam"],
            amphoraApp: URL(fileURLWithPath: "/Applications/Amphora.app"),
            icon: icon, desktop: desk)

        // A colon is a path separator in the Finder, so it cannot stay.
        #expect(bundle.lastPathComponent == "The Witcher 3 - Wild Hunt.app")
        let executable = bundle.appendingPathComponent("Contents/MacOS/The Witcher 3 - Wild Hunt")
        #expect(fm.isExecutableFile(atPath: executable.path))
        #expect(fm.fileExists(atPath: bundle.appendingPathComponent("Contents/Resources/icon.icns").path))

        let script = try String(contentsOf: executable, encoding: .utf8)
        #expect(script.contains("'launch' 'the-witcher-3-wild-hunt' '--bottle' 'Steam'"))
        #expect(script.contains("/Applications/Amphora.app"))
        // Moving Amphora must not break the shortcut.
        #expect(script.contains(DesktopShortcut.appBundleID))

        let plist = try String(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
        #expect(plist.contains("<key>CFBundleIconFile</key><string>icon</string>"))
        #expect(plist.contains("<string>The Witcher 3 - Wild Hunt</string>"))
    }

    /// A bottle name is the user's to choose, so it reaches the shell as data.
    @Test func quotesWhatItIsGiven() throws {
        #expect(DesktopShortcut.shellQuoted("Epic Beta") == "'Epic Beta'")
        #expect(DesktopShortcut.shellQuoted(#"it's; rm -rf /"#) == #"'it'\''s; rm -rf /'"#)

        let desk = try desktop()
        defer { try? fm.removeItem(at: desk) }
        let bundle = try DesktopShortcut.make(name: "Game", arguments: ["launch", "x", "--bottle", "it's mine"],
                                              amphoraApp: nil, icon: nil, desktop: desk)
        let script = try String(contentsOf: bundle.appendingPathComponent("Contents/MacOS/Game"), encoding: .utf8)
        #expect(script.contains(#"'--bottle' 'it'\''s mine'"#))
        // Without an icon the bundle is still valid, and claims none.
        #expect(!script.isEmpty)
        let plist = try String(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
        #expect(!plist.contains("CFBundleIconFile"))
    }

    @Test func replacesOneOfTheSameName() throws {
        let desk = try desktop()
        defer { try? fm.removeItem(at: desk) }
        _ = try DesktopShortcut.make(name: "Game", arguments: ["launch", "old"], amphoraApp: nil, icon: nil, desktop: desk)
        let second = try DesktopShortcut.make(name: "Game", arguments: ["launch", "new"], amphoraApp: nil, icon: nil, desktop: desk)
        let script = try String(contentsOf: second.appendingPathComponent("Contents/MacOS/Game"), encoding: .utf8)
        #expect(script.contains("'launch' 'new'"))
        #expect(!script.contains("'old'"))
        #expect(try fm.contentsOfDirectory(atPath: desk.path) == ["Game.app"])
    }

    @Test func refusesAShortcutWithNothingToRun() throws {
        let desk = try desktop()
        defer { try? fm.removeItem(at: desk) }
        #expect(throws: DesktopShortcut.ShortcutError.self) {
            try DesktopShortcut.make(name: "Game", arguments: [], amphoraApp: nil, icon: nil, desktop: desk)
        }
    }
}

@Suite("A game's icon")
struct GameIconTests {
    private let fm = FileManager.default

    /// Real art on this machine, when a bottle has cached some; otherwise the
    /// fallback path, which has to produce an icon just the same.
    @Test func writesAnICNSWithArtAndWithout() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("amphora-icon-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let plain = try GameIcon.makeICNS(from: nil, name: "Knight Online", into: dir)
        #expect(fm.fileExists(atPath: plain.path))
        let size = try #require(try fm.attributesOfItem(atPath: plain.path)[.size] as? Int)
        #expect(size > 4096, "an icns holds ten renderings, not a stub")
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("knight-online.iconset").path),
                "the iconset is scaffolding and does not stay")

        // A one-pixel image stands in for store art: what matters is that the
        // drawing path runs and the result is a different file.
        let art = dir.appendingPathComponent("header.png")
        let pixel = CGContext(data: nil, width: 460, height: 215, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        pixel.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        pixel.fill(CGRect(x: 0, y: 0, width: 460, height: 215))
        let rep = NSBitmapImageRep(cgImage: pixel.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: art)

        let withArt = try GameIcon.makeICNS(from: art, name: "Knight Online", into: dir)
        #expect(withArt.path == plain.path, "the same game writes the same file")
        let after = try #require(try fm.attributesOfItem(atPath: withArt.path)[.size] as? Int)
        #expect(after != size, "the art is in there")
    }
}
