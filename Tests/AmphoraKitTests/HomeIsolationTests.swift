import Foundation
import Testing
@testable import AmphoraKit

@Suite("Home isolation")
struct HomeIsolationTests {
    private let fm = FileManager.default

    private func tempDir(_ label: String) throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func isPlainEmptyFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil
            && fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && ((try? fm.contentsOfDirectory(atPath: url.path)) ?? ["?"]).isEmpty
    }

    /// The links Wine 11.0 left in new prefixes on 2026-09-14 (Videos goes to
    /// ~/Movies), plus the cases that must be left alone.
    @Test func replacesLinksIntoHomeWithFoldersAndLeavesTheMacFoldersAlone() throws {
        let root = try tempDir("isolate")
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        for name in ["Desktop", "Documents", "Movies", "Templates"] {
            try fm.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("keep".utf8).write(to: home.appendingPathComponent("Desktop/note.txt"))
        let elsewhere = root.appendingPathComponent("elsewhere")
        let twin = root.appendingPathComponent("home2/Downloads")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createDirectory(at: twin, withIntermediateDirectories: true)

        let prefix = root.appendingPathComponent("prefix")
        let user = prefix.appendingPathComponent("drive_c/users/tester")
        let windows = user.appendingPathComponent("AppData/Roaming/Microsoft/Windows")
        try fm.createDirectory(at: windows, withIntermediateDirectories: true)
        func link(_ path: URL, to target: URL) throws {
            try fm.createSymbolicLink(atPath: path.path, withDestinationPath: target.path)
        }
        try link(user.appendingPathComponent("Desktop"), to: home.appendingPathComponent("Desktop"))
        try link(user.appendingPathComponent("Documents"), to: home.appendingPathComponent("Documents"))
        try link(user.appendingPathComponent("Videos"), to: home.appendingPathComponent("Movies"))
        try link(windows.appendingPathComponent("Templates"), to: home.appendingPathComponent("Templates"))
        // Outside home, and in a folder whose path only starts like home's: left alone.
        try link(user.appendingPathComponent("Music"), to: elsewhere)
        try link(user.appendingPathComponent("Downloads"), to: twin)
        // Already a folder.
        try fm.createDirectory(at: user.appendingPathComponent("Pictures"), withIntermediateDirectories: false)

        #expect(HomeIsolation.links(prefix: prefix, home: home.path).map(\.name).sorted()
                == ["Desktop", "Documents", "Templates", "Videos"])

        let dry = try HomeIsolation.isolate(prefix: prefix, home: home.path, dryRun: true, log: { _ in })
        #expect(dry.count == 4)
        #expect((try? fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Desktop").path)) != nil)

        let changed = try HomeIsolation.isolate(prefix: prefix, home: home.path, log: { _ in })
        #expect(changed.count == 4)
        for folder in [user.appendingPathComponent("Desktop"), user.appendingPathComponent("Documents"),
                       user.appendingPathComponent("Videos"), windows.appendingPathComponent("Templates")] {
            #expect(isPlainEmptyFolder(folder), "\(folder.lastPathComponent) should now be a folder in the bottle")
        }
        #expect(fm.fileExists(atPath: home.appendingPathComponent("Desktop/note.txt").path))
        #expect(try fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Music").path) == elsewhere.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: user.appendingPathComponent("Downloads").path) == twin.path)

        #expect(HomeIsolation.links(prefix: prefix, home: home.path).isEmpty)
        #expect(try HomeIsolation.isolate(prefix: prefix, home: home.path, log: { _ in }).isEmpty)
    }

    /// Wine links a shell folder only when it is missing, so isolating a bottle
    /// also creates the ones that are not there yet -- otherwise the next
    /// installer's desktop shortcut lands on the Mac's desktop. A build derived
    /// from CrossOver instead keeps a real Desktop with a link to the Mac's
    /// inside it, which goes without a folder taking its place.
    @Test func createsMissingFoldersAndRemovesALinkLeftInsideOne() throws {
        let root = try tempDir("isolate-create")
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: home.appendingPathComponent("Desktop/note.txt"))

        let prefix = root.appendingPathComponent("prefix")
        let user = prefix.appendingPathComponent("drive_c/users/crossover")
        let publicUser = prefix.appendingPathComponent("drive_c/users/Public")
        try fm.createDirectory(at: user.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        try fm.createDirectory(at: publicUser, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: user.appendingPathComponent("Desktop/My Mac Desktop").path,
                                  withDestinationPath: home.appendingPathComponent("Desktop").path)
        try Data("shortcut".utf8).write(to: user.appendingPathComponent("Desktop/Epic Games Launcher.lnk"))

        let changed = try HomeIsolation.isolate(prefix: prefix, home: home.path, log: { _ in })
        #expect(changed.map(\.name) == ["My Mac Desktop"])
        #expect(!fm.fileExists(atPath: user.appendingPathComponent("Desktop/My Mac Desktop").path))
        #expect(fm.fileExists(atPath: user.appendingPathComponent("Desktop/Epic Games Launcher.lnk").path),
                "the bottle's own desktop keeps its shortcuts")
        #expect(fm.fileExists(atPath: home.appendingPathComponent("Desktop/note.txt").path))
        for name in ["Documents", "Downloads", "Music", "Pictures", "Videos"] {
            #expect(isPlainEmptyFolder(user.appendingPathComponent(name)))
        }
        #expect(isPlainEmptyFolder(user.appendingPathComponent("AppData/Roaming/Microsoft/Windows/Templates")))
        #expect((try? fm.contentsOfDirectory(atPath: publicUser.path))?.isEmpty == true, "Public keeps whatever Wine gave it")
    }

    @Test func aPrefixWithoutUsersHasNoLinks() throws {
        let root = try tempDir("isolate-empty")
        defer { try? fm.removeItem(at: root) }
        #expect(HomeIsolation.links(prefix: root, home: root.path).isEmpty)
    }
}
