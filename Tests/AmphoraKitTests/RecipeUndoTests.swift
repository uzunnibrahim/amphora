import Foundation
import Testing
@testable import AmphoraKit

/// Collects log lines from a @Sendable closure; the test drives it one line at
/// a time, so plain storage is enough.
final class Notes: @unchecked Sendable {
    private(set) var lines: [String] = []
    func append(_ line: String) { lines.append(line) }
}

@Suite("Undoing a recipe")
struct RecipeUndoTests {
    private let fm = FileManager.default

    private func tempBottle(_ label: String) throws -> (root: URL, bottle: Bottle) {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-undo-\(label)-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Steam")
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
        let config = AmphoraBottleConfig(name: "Steam", engineID: "whiskywine-3.1.1", backend: "whiskywine",
                                         engineVersion: "3.1.1", createdAt: "2026-09-16T00:00:00Z")
        try config.write(to: prefix)
        let bottle = Bottle(name: "Steam", url: prefix, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")
        return (root, bottle)
    }

    /// A record from before undo existed still reads, and says so rather than
    /// pretending it can put anything back.
    @Test func aRecordWithoutARollbackRefusesToGuess() throws {
        let made = try tempBottle("old-record")
        defer { try? fm.removeItem(at: made.root) }
        let old = """
        {"the-witcher-3-wild-hunt": {"appliedAt": "2026-09-15T08:43:51Z", "engine": "whiskywine-3.1.1",
         "actions": ["dxvk placed"]}}
        """
        try Data(old.utf8).write(to: made.bottle.url.appendingPathComponent(AppliedRecipe.fileName))

        let entry = try #require(AppliedRecipe.all(in: made.bottle)["the-witcher-3-wild-hunt"])
        #expect(entry.rollback == nil)
        #expect(entry.actions == ["dxvk placed"])
        #expect(throws: RecipeApplier.ApplyError.self) {
            try RecipeApplier.undo(recipeID: "the-witcher-3-wild-hunt", bottle: made.bottle,
                                   engine: (receipt: EngineReceipt(id: "whiskywine-3.1.1", backend: "whiskywine",
                                                                   version: "3.1.1", url: "https://example.invalid",
                                                                   sha256: String(repeating: "0", count: 64),
                                                                   installedAt: "2026-09-16T00:00:00Z",
                                                                   wineBinary: "bin/wine", wineVersion: nil),
                                            directory: made.root),
                                   log: { _ in })
        }
    }

    /// The game's own file goes back to what it shipped with, the bottle's
    /// variables go back to what they were, and the record is gone afterwards.
    @Test func putsBackAGameFileAndTheBottlesVariables() throws {
        let made = try tempBottle("restore")
        defer { try? fm.removeItem(at: made.root) }
        let gameDir = made.bottle.url.appendingPathComponent("drive_c/Game")
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try Data(#"{"renderer": "DirectX 11"}"#.utf8).write(to: gameDir.appendingPathComponent("settings.json"))
        try Data(#"{"renderer": "DirectX 12"}"#.utf8).write(to: gameDir.appendingPathComponent("settings.json.amphora-backup"))

        var config = try #require(AmphoraBottleConfig.load(from: made.bottle.url))
        config.environment = ["DXVK_HUD": "fps", "LC_ALL": "C"]
        try config.write(to: made.bottle.url)

        var rollback = Rollback()
        rollback.gameFiles = [.init(path: #"C:\Game\settings.json"#, backup: #"C:\Game\settings.json.amphora-backup"#)]
        rollback.environment = ["LC_ALL": "en_US.UTF-8"]   // it had this before
        rollback.environmentAdded = ["DXVK_HUD"]           // and not this
        rollback.placedDXVK = true
        try AppliedRecipe.write(["test-recipe": AppliedRecipe(appliedAt: "2026-09-16T00:00:00Z",
                                                              engine: "whiskywine-3.1.1",
                                                              actions: ["config C:\\Game\\settings.json /renderer = DirectX 11"],
                                                              rollback: rollback)],
                                to: made.bottle)

        let notes = Notes()
        let undone = try RecipeApplier.undo(
            recipeID: "test-recipe", bottle: made.bottle,
            engine: (receipt: EngineReceipt(id: "whiskywine-3.1.1", backend: "whiskywine", version: "3.1.1",
                                            url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                                            installedAt: "2026-09-16T00:00:00Z", wineBinary: "bin/wine", wineVersion: nil),
                     directory: made.root),
            log: { notes.append($0) })


        #expect(undone == 2, "the file and the variables")
        #expect(try String(contentsOf: gameDir.appendingPathComponent("settings.json"), encoding: .utf8)
                == #"{"renderer": "DirectX 12"}"#)
        let after = try #require(AmphoraBottleConfig.load(from: made.bottle.url)?.environment)
        #expect(after == ["LC_ALL": "en_US.UTF-8"], "the added variable is gone, the changed one is back")
        #expect(AppliedRecipe.all(in: made.bottle).isEmpty, "the record goes with the changes")
        #expect(notes.lines.contains { $0.contains("DXVK stays") })
    }

    /// reg query prints the value in a column layout, and data can hold spaces
    /// or be empty -- the empty one is how a disabled DLL override reads.
    @Test func readsAValueOutOfRegQueryOutput() {
        let output = """
        HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\witcher3.exe\\DllOverrides
            d3d11    REG_SZ    native,builtin
            d3d12    REG_SZ
        """
        #expect(RecipeApplier.parseRegistryQuery(output, name: "d3d11").map { "\($0.type) \($0.data)" } == "REG_SZ native,builtin")
        #expect(RecipeApplier.parseRegistryQuery(output, name: "d3d12").map { "\($0.type) [\($0.data)]" } == "REG_SZ []")
        #expect(RecipeApplier.parseRegistryQuery(output, name: "dxgi") == nil)

        let spaced = "    CSDVersion    REG_SZ    Service Pack 1"
        #expect(RecipeApplier.parseRegistryQuery(spaced, name: "CSDVersion")?.data == "Service Pack 1")
    }
}
