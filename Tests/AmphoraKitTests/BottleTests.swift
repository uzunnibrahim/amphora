import Foundation
import Testing
@testable import AmphoraKit

@Suite("Amphora bottles")
struct BottleTests {
    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fakeEngine(in root: URL, withWine: Bool = true) throws -> (receipt: EngineReceipt, directory: URL) {
        let dir = root.appendingPathComponent("wine-staging-11.17")
        let bin = dir.appendingPathComponent("Wine Staging.app/Contents/Resources/wine/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        if withWine {
            FileManager.default.createFile(atPath: bin.appendingPathComponent("wine").path, contents: Data(),
                                           attributes: [.posixPermissions: 0o755])
        }
        let receipt = EngineReceipt(id: "wine-staging-11.17", backend: "wine-staging", version: "11.17",
                                    url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                                    installedAt: "2026-09-14T00:00:00Z",
                                    wineBinary: "Wine Staging.app/Contents/Resources/wine/bin/wine", wineVersion: nil)
        return (receipt, dir)
    }

    @Test(arguments: ["Steam", "Epic Games", "a-b_c.d", "RDR2"])
    func acceptsReasonableNames(_ name: String) throws {
        try BottleManager.validate(name: name)
    }

    @Test(arguments: ["", " lead", "../x", "a/b", ".hidden", String(repeating: "x", count: 65)])
    func rejectsUnsafeNames(_ name: String) {
        #expect(throws: BottleManager.BottleError.self) { try BottleManager.validate(name: name) }
    }

    @Test func environmentPointsWineAtThePrefix() {
        let env = BottleManager.environment(prefix: URL(fileURLWithPath: "/tmp/p"), extra: ["WINEDLLOVERRIDES": "mscoree,mshtml="])
        #expect(env["WINEPREFIX"] == "/tmp/p")
        #expect(env["WINEDLLOVERRIDES"] == "mscoree,mshtml=")
        #expect(env["WINEDEBUG"] != nil)
    }

    /// A bottle's own variables reach every program in it, the way CrossOver's
    /// cxbottle.conf ones do, and a caller can still override one for a run.
    @Test func theBottlesOwnVariablesAreExported() throws {
        let root = try tempDir("bottle-env")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = AmphoraBottleConfig(name: "Steam", engineID: "whiskywine-3.1.1", backend: "whiskywine",
                                         engineVersion: "3.1.1", createdAt: "2026-09-15T00:00:00Z")
        config.environment = ["DXVK_HUD": "fps", "LC_ALL": "en_US.UTF-8"]
        try config.write(to: root)

        let env = BottleManager.environment(prefix: root, extra: ["LC_ALL": "C"])
        #expect(env["DXVK_HUD"] == "fps")
        #expect(env["LC_ALL"] == "C", "what the caller passes wins for that run")
        #expect(env["WINEPREFIX"] == root.path)
        #expect(AmphoraBottleConfig.load(from: root)?.environment?["DXVK_HUD"] == "fps")
    }

    @Test func dryRunCreatesNothing() throws {
        let root = try tempDir("bottles-dry")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try fakeEngine(in: root.appendingPathComponent("Engines"))
        let bottles = root.appendingPathComponent("Bottles")
        #expect(try BottleManager.create(name: "Steam", engine: engine, root: bottles, dryRun: true, log: { _ in }) == nil)
        #expect(!FileManager.default.fileExists(atPath: bottles.path))
    }

    @Test func refusesAnExistingNameAndAMissingWine() throws {
        let root = try tempDir("bottles-refuse")
        defer { try? FileManager.default.removeItem(at: root) }
        let bottles = root.appendingPathComponent("Bottles")
        try FileManager.default.createDirectory(at: bottles.appendingPathComponent("Steam"), withIntermediateDirectories: true)
        let engine = try fakeEngine(in: root.appendingPathComponent("Engines"))
        #expect(throws: BottleManager.BottleError.self) {
            try BottleManager.create(name: "Steam", engine: engine, root: bottles, dryRun: true, log: { _ in })
        }
        let broken = try fakeEngine(in: root.appendingPathComponent("Broken"), withWine: false)
        #expect(throws: BottleManager.BottleError.self) {
            try BottleManager.create(name: "Epic", engine: broken, root: bottles, dryRun: true, log: { _ in })
        }
    }

    /// An Amphora bottle holding the real Epic manifest is found, typed as
    /// Amphora's, and its game carries the Windows path launch resolves $GAME_DIR to.
    @Test func scansAmphoraBottlesWithTheirGames() throws {
        let root = try tempDir("bottles-scan")
        defer { try? FileManager.default.removeItem(at: root) }
        let prefix = root.appendingPathComponent("Epic")
        let manifests = prefix.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests")
        try FileManager.default.createDirectory(at: manifests, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TestPaths.fixture("epic/944DFE1E140E1BEC5C9BC98C4A430773.item"),
                                         to: manifests.appendingPathComponent("944DFE1E140E1BEC5C9BC98C4A430773.item"))
        let config = AmphoraBottleConfig(name: "Epic", engineID: "wine-staging-11.17", backend: "wine-staging",
                                         engineVersion: "11.17", createdAt: "2026-09-14T00:00:00Z")
        try JSONEncoder().encode(config).write(to: prefix.appendingPathComponent(AmphoraBottleConfig.fileName))
        // A folder without a config is not an Amphora bottle.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("stray"), withIntermediateDirectories: true)

        #expect(AmphoraBottleConfig.load(from: prefix) == config)
        let bottles = BottleScanner.scanAmphora(root: root)
        #expect(bottles.map(\.name) == ["Epic"])
        let bottle = try #require(bottles.first)
        #expect(bottle.kind == .amphora)
        #expect(bottle.engineID == "wine-staging-11.17")
        #expect(bottle.graphicsBackend == nil)
        #expect(bottle.games.first?.installWindowsPath == #"C:\Program Files\Epic Games\RedDeadRedemption2"#)
    }
}
