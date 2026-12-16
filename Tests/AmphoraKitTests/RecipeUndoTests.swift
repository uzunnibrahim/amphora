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

    private var engine: (receipt: EngineReceipt, directory: URL) {
        (receipt: EngineReceipt(id: "whiskywine-3.1.1", backend: "whiskywine", version: "3.1.1",
                                url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                                installedAt: "2026-09-16T00:00:00Z", wineBinary: "bin/wine", wineVersion: nil),
         directory: fm.temporaryDirectory)
    }

    private func record(_ rollback: Rollback, partial: Bool? = nil, in bottle: Bottle) throws {
        try AppliedRecipe.write(["test-recipe": AppliedRecipe(appliedAt: "2026-09-16T00:00:00Z",
                                                              engine: "whiskywine-3.1.1", actions: [],
                                                              rollback: rollback, partial: partial)],
                                to: bottle)
    }

    /// The game has rewritten its config since the recipe was applied. Undo
    /// changes the recipe's one value back and keeps the rest, rather than
    /// laying the old copy of the whole file over it.
    @Test func changesOneValueBackAndKeepsWhatTheGameWroteSince() throws {
        let made = try tempBottle("one-value")
        defer { try? fm.removeItem(at: made.root) }
        let gameDir = made.bottle.url.appendingPathComponent("drive_c/Game")
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        let file = gameDir.appendingPathComponent("settings.json")
        try Data(#"{"renderer": "DirectX 11", "volume": "80"}"#.utf8).write(to: file)
        try Data(#"{"renderer": "DirectX 12"}"#.utf8).write(to: gameDir.appendingPathComponent("settings.json.amphora-backup"))

        var rollback = Rollback()
        rollback.gameFiles = [.init(path: #"C:\Game\settings.json"#, backup: #"C:\Game\settings.json.amphora-backup"#,
                                    pointer: "/renderer", from: "DirectX 12", to: "DirectX 11")]
        try record(rollback, in: made.bottle)

        let undone = try RecipeApplier.undo(recipeID: "test-recipe", bottle: made.bottle, engine: engine, log: { _ in })
        #expect(undone == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"renderer": "DirectX 12", "volume": "80"}"#)
    }

    /// A file the recipe installed goes: the original comes back from the copy
    /// kept beside it, and one that replaced nothing is simply removed.
    @Test func takesOutWhatTheRecipeInstalled() throws {
        let made = try tempBottle("artifacts")
        defer { try? fm.removeItem(at: made.root) }
        let gameDir = made.bottle.url.appendingPathComponent("drive_c/Game")
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try Data("shim".utf8).write(to: gameDir.appendingPathComponent("amd_ags_x64.dll"))
        try Data("original".utf8).write(to: gameDir.appendingPathComponent("amd_ags_orig.dll"))
        try Data("added".utf8).write(to: gameDir.appendingPathComponent("extra.dll"))
        try Data("overwrote".utf8).write(to: gameDir.appendingPathComponent("nobackup.dll"))

        var rollback = Rollback()
        rollback.artifacts = [
            .init(installTo: #"C:\Game\amd_ags_x64.dll"#, backup: "amd_ags_orig.dll", replaced: true),
            .init(installTo: #"C:\Game\extra.dll"#, backup: nil, replaced: false),
            .init(installTo: #"C:\Game\nobackup.dll"#, backup: nil, replaced: true),
        ]
        try record(rollback, in: made.bottle)

        let notes = Notes()
        let undone = try RecipeApplier.undo(recipeID: "test-recipe", bottle: made.bottle, engine: engine,
                                            log: { notes.append($0) })
        #expect(undone == 2)
        #expect(try String(contentsOf: gameDir.appendingPathComponent("amd_ags_x64.dll"), encoding: .utf8) == "original")
        #expect(!fm.fileExists(atPath: gameDir.appendingPathComponent("amd_ags_orig.dll").path))
        #expect(!fm.fileExists(atPath: gameDir.appendingPathComponent("extra.dll").path))
        #expect(fm.fileExists(atPath: gameDir.appendingPathComponent("nobackup.dll").path),
                "with no copy of what it replaced, leaving it is the only honest thing")
        #expect(notes.lines.contains { $0.contains("kept no copy") })
    }

    /// A record from an apply that stopped half-way is there for undo, and does
    /// not make the recipe count as set up.
    @Test func aHalfAppliedRecipeIsNotApplied() throws {
        let made = try tempBottle("partial")
        defer { try? fm.removeItem(at: made.root) }
        var rollback = Rollback()
        rollback.environmentAdded = ["DXVK_HUD"]
        try record(rollback, partial: true, in: made.bottle)
        #expect(RecipeLibrary.applied(in: made.bottle).isEmpty)
        #expect(AppliedRecipe.all(in: made.bottle)["test-recipe"]?.rollback == rollback)

        try record(rollback, in: made.bottle)
        #expect(RecipeLibrary.applied(in: made.bottle) == ["test-recipe"])
    }

    /// The file spells a Windows path with doubled backslashes; the recipe
    /// gives the value itself.
    @Test func editsAValueJSONHasToEscape() throws {
        let made = try tempBottle("escapes")
        defer { try? fm.removeItem(at: made.root) }
        let file = made.root.appendingPathComponent("config.json")
        try Data(#"{"path": "C:\\Games\\W3", "url": "a\/b"}"#.utf8).write(to: file)

        #expect(try JSONFileEdit.apply(at: file, pointer: "/path", from: #"C:\Games\W3"#, to: #"D:\W3"#))
        #expect(try JSONFileEdit.apply(at: file, pointer: "/url", from: "a/b", to: "c"))
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"path": "D:\\W3", "url": "c"}"#)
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
