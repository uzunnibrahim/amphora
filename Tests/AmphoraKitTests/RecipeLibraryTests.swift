import Foundation
import Testing
@testable import AmphoraKit

@Suite("Recipe library")
struct RecipeLibraryTests {
    private let fm = FileManager.default

    private func recipe(id: String, gameName: String, appID: Int, args: [String] = []) -> String {
        """
        schema: 1
        id: \(id)
        game: { name: "\(gameName)", stores: [{ store: steam, steam_appid: \(appID) }] }
        requires: { engine: { backend: whiskywine }, graphics: { stack: dxvk } }
        launch: { target: { kind: steam_app, steam_appid: \(appID), args: [\(args.map { "\"\($0)\"" }.joined(separator: ", "))] } }
        sources: [{ claim: c, accessed_on: "2026-09-15" }]
        """
    }

    /// A recipe exported from this machine's own bottle describes this machine
    /// better than the one the build shipped with, so it wins.
    @Test func exportedRecipesWinOverTheOnesTheBuildShipsWith() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-library-\(UUID().uuidString)")
        let builtIn = root.appendingPathComponent("builtin")
        let exported = root.appendingPathComponent("exported")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: builtIn, withIntermediateDirectories: true)
        try fm.createDirectory(at: exported, withIntermediateDirectories: true)
        try recipe(id: "game-a", gameName: "Shipped", appID: 1).write(to: builtIn.appendingPathComponent("game-a.yaml"), atomically: true, encoding: .utf8)
        try recipe(id: "game-a", gameName: "Exported", appID: 1, args: ["--launcher-skip"])
            .write(to: exported.appendingPathComponent("game-a.yaml"), atomically: true, encoding: .utf8)
        try recipe(id: "game-b", gameName: "Only exported", appID: 2)
            .write(to: exported.appendingPathComponent("game-b.yaml"), atomically: true, encoding: .utf8)
        // Not a recipe: left out, not reported here.
        try "nonsense: [".write(to: exported.appendingPathComponent("broken.yaml"), atomically: true, encoding: .utf8)

        let entries = RecipeLibrary.all(builtIn: builtIn, exported: exported)
        #expect(entries.map(\.id) == ["game-a", "game-b"])
        #expect(entries.first?.gameName == "Exported")
        #expect(entries.first?.steamLaunch?.arguments == ["--launcher-skip"])
        #expect(entries.first?.backend == "whiskywine")
    }

    @Test func matchesAGameByItsStoreIdentity() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-library-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try recipe(id: "game-a", gameName: "A", appID: 292030).write(to: root.appendingPathComponent("game-a.yaml"), atomically: true, encoding: .utf8)
        let entry = try #require(RecipeLibrary.load(from: root).first)

        func game(appID: Int?, epic: String?) -> InstalledGame {
            InstalledGame(store: appID != nil ? .steam : .epic, name: "x", steamAppID: appID, epicAppName: epic,
                          installURL: nil, installWindowsPath: nil, sizeBytes: nil, launchExecutable: nil,
                          gameProcess: nil, downloadIncomplete: false)
        }
        #expect(entry.matches(game(appID: 292030, epic: nil)))
        #expect(!entry.matches(game(appID: 480, epic: nil)))
        #expect(!entry.matches(game(appID: nil, epic: "Heather")))
    }
}
