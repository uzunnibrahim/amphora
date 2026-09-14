import Foundation
import Testing
@testable import AmphoraKit

@Suite("Bottle scanner")
struct BottleScannerTests {
    @Test func parsesRealBottleConf() throws {
        let text = try String(contentsOf: TestPaths.fixture("crossover/cxbottle-excerpt.conf"), encoding: .utf8)
        let conf = BottleScanner.parseConf(text)
        #expect(conf["Bottle"]?["Template"] == "win10_64")
        #expect(conf["Bottle"]?["Version"] == "26.3.0.39832")
        #expect(conf["EnvironmentVariables"] == ["CX_BOTTLE_CREATOR_APPID": "com.codeweavers.c4.206", "WINEMSYNC": "1"],
                "the commented-out PROMPT line must not appear")
    }

    @Test(arguments: [
        (["CX_GRAPHICS_BACKEND": "dxmt", "WINEDXVK": "1"], "dxmt"),
        (["WINEDXVK": "1", "WINED3DMETAL": "1"], "dxvk"),
        (["WINED3DMETAL": "1"], "d3dmetal"),
        (["WINEMSYNC": "1"], nil),
    ] as [([String: String], String?)])
    func graphicsBackendPrecedenceMatchesCrossOverUpgrade(env: [String: String], expected: String?) {
        let bottle = Bottle(name: "b", url: URL(fileURLWithPath: "/"), template: nil, version: nil,
                            wineArch: nil, environment: env, games: [])
        #expect(bottle.graphicsBackend == expected)
    }

    @Test func crossOverVersionFromRealOutput() {
        let output = """
        Product Name: CrossOver
        Public Version: 26.3.0
        Product Version: 26.3.0.39832
        Build Tag: cxoffice-26.3.0rc2
        """
        #expect(EngineProbe.parseCrossOverVersion(output) == "26.3.0")
        #expect(EngineProbe.parseCrossOverVersion("garbage") == nil)
    }

    @Test(arguments: [("Apple M4 Pro", "m4-pro"), ("Apple M4", "m4"), ("Apple M2 Ultra", "m2-ultra")])
    func chipSlug(brand: String, slug: String) {
        #expect(SystemInfo.chipSlug(brand) == slug)
    }

    /// Lays the real fixtures out the way they sit inside a CrossOver bottle and
    /// checks the scanner finds both games through the prefix's own drive link.
    @Test func findsSteamAndEpicGamesInABottle() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-bottles-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let bottle = root.appendingPathComponent("Mixed")

        func place(_ fixture: String, at relative: String) throws {
            let dest = bottle.appendingPathComponent(relative)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: TestPaths.fixture(fixture), to: dest)
        }
        try place("crossover/cxbottle-excerpt.conf", at: "cxbottle.conf")
        try place("steam/appmanifest_292030.acf", at: "drive_c/Program Files (x86)/Steam/steamapps/appmanifest_292030.acf")
        try place("steam/libraryfolders.vdf", at: "drive_c/Program Files (x86)/Steam/steamapps/libraryfolders.vdf")
        try place("epic/944DFE1E140E1BEC5C9BC98C4A430773.item",
                  at: "drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests/944DFE1E140E1BEC5C9BC98C4A430773.item")
        try fm.createDirectory(at: bottle.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bottle.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")

        let bottles = BottleScanner.scan(root: root)
        #expect(bottles.map(\.name) == ["Mixed"])
        let games = try #require(bottles.first).games

        let witcher = try #require(games.first { $0.steamAppID == 292030 })
        #expect(witcher.downloadIncomplete)
        #expect(games.filter { $0.steamAppID == 292030 }.count == 1, "default library and vdf library are the same place")

        let rdr2 = try #require(games.first { $0.epicAppName == "Heather" })
        #expect(rdr2.gameProcess == "RDR2.exe")
        #expect(rdr2.installURL?.path.hasSuffix("drive_c/Program Files/Epic Games/RedDeadRedemption2") == true)
    }
}
