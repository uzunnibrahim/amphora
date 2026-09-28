import Foundation
import Testing
@testable import AmphoraKit

@Suite("Deleting a game")
struct GameRemovalTests {
    private let fm = FileManager.default

    private func rig(kind: Bottle.Kind = .amphora) throws -> (root: URL, bottle: Bottle, game: InstalledGame) {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-rmgame-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Steam")
        let apps = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps")
        let folder = apps.appendingPathComponent("common/Anomaly Agent")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 2048).write(to: folder.appendingPathComponent("Anomaly Agent.exe"))
        try Data("\"AppState\"".utf8).write(to: apps.appendingPathComponent("appmanifest_2378620.acf"))
        // A game the store keeps a record of but whose files are elsewhere.
        try Data("\"AppState\"".utf8).write(to: apps.appendingPathComponent("appmanifest_999.acf"))

        let game = InstalledGame(store: .steam, name: "Anomaly Agent", steamAppID: 2378620, epicAppName: nil,
                                 installURL: folder, installWindowsPath: nil, sizeBytes: 2048,
                                 launchExecutable: nil, gameProcess: nil, downloadIncomplete: false)
        let bottle = Bottle(name: "Steam", url: prefix, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [game], kind: kind, engineID: "whiskywine-3.1.1")
        return (root, bottle, game)
    }

    /// The store's own record goes with the files: left behind, the store still
    /// offers to play something that is not there.
    @Test func takesTheFilesAndTheStoresRecord() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }

        let held = GameRemoval.contents(of: r.game, in: r.bottle)
        #expect(held.folder != nil)
        #expect(held.manifest?.lastPathComponent == "appmanifest_2378620.acf")
        #expect(held.sizeBytes >= 2048)

        #expect(throws: GameRemoval.RemovalError.self) {
            try GameRemoval.remove(r.game, in: r.bottle, confirmed: false, log: { _ in })
        }
        #expect(fm.fileExists(atPath: held.folder!.path), "an unconfirmed delete deletes nothing")

        try GameRemoval.remove(r.game, in: r.bottle, confirmed: true, log: { _ in })
        #expect(!fm.fileExists(atPath: held.folder!.path))
        #expect(!fm.fileExists(atPath: held.manifest!.path))
        // Another game's record is not this game's business.
        let other = r.bottle.url.appendingPathComponent(
            "drive_c/Program Files (x86)/Steam/steamapps/appmanifest_999.acf")
        #expect(fm.fileExists(atPath: other.path))
    }

    @Test func leavesACrossOverBottleAlone() throws {
        let r = try rig(kind: .crossover)
        defer { try? fm.removeItem(at: r.root) }
        #expect(throws: GameRemoval.RemovalError.self) {
            try GameRemoval.remove(r.game, in: r.bottle, confirmed: true, log: { _ in })
        }
        #expect(fm.fileExists(atPath: r.game.installURL!.path))
    }

    /// What Amphora points at DXVK when a game has no recipe: the game, not the
    /// crash reporter the engine ships beside it.
    @Test func picksTheGamesOwnExecutables() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let folder = r.game.installURL!
        fm.createFile(atPath: folder.appendingPathComponent("UnityCrashHandler64.exe").path, contents: Data())
        try fm.createDirectory(at: folder.appendingPathComponent("_CommonRedist/vcredist"),
                               withIntermediateDirectories: true)
        fm.createFile(atPath: folder.appendingPathComponent("_CommonRedist/vcredist/vcredist_x64.exe").path,
                      contents: Data())

        let found = StoreInstaller.gameExecutables(in: r.game)
        #expect(found == ["Anomaly Agent.exe"])
    }
}
