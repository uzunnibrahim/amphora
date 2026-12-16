import Foundation
import Testing
@testable import AmphoraKit

/// Inputs that are legal and unkind: a game called "Baldur's Gate 3", a store
/// record with a field missing, a recipe that names a path outside its bottle.
@Suite("Unkind input")
struct HardeningTests {
    private let fm = FileManager.default

    private func scratch(_ label: String) throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A prefix with the two drives Wine gives every bottle.
    private func bottle(in root: URL, games: [InstalledGame] = []) throws -> Bottle {
        let prefix = root.appendingPathComponent("Steam")
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path,
                                  withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/z:").path,
                                  withDestinationPath: "/")
        return Bottle(name: "Steam", url: prefix, template: nil, version: nil, wineArch: nil,
                      environment: [:], games: games, kind: .amphora, engineID: "whiskywine-3.1.1")
    }

    private func game(_ name: String, store: InstalledGame.Store = .steam, appID: Int? = 1,
                      epic: String? = nil, at folder: URL?) -> InstalledGame {
        InstalledGame(store: store, name: name, steamAppID: appID, epicAppName: epic,
                      installURL: folder, installWindowsPath: nil, sizeBytes: nil,
                      launchExecutable: nil, gameProcess: nil, downloadIncomplete: false)
    }

    // MARK: - Desktop shortcuts

    @Test(arguments: ["Baldur's Gate 3", "Ratchet & Clank", "Tom `id` $(id) \"Quoted\"", "Two\nLines"])
    func aShortcutSurvivesAnyGameName(name: String) throws {
        let desk = try scratch("desk")
        defer { try? fm.removeItem(at: desk) }
        let bundle = try DesktopShortcut.make(name: name, arguments: ["launch", "x"],
                                              amphoraApp: nil, icon: nil, desktop: desk)
        let safe = DesktopShortcut.fileName(for: name)
        let script = bundle.appendingPathComponent("Contents/MacOS/\(safe)")
        let check = try #require(Shell.run("/bin/sh", ["-n", script.path]))
        #expect(check.status == 0, "the script must parse: \(check.output)")

        let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleExecutable"] as? String == safe)
        #expect(plist["CFBundleName"] as? String == safe)
    }

    @Test func aShortcutDoesNotReplaceAnApplicationThatIsNotOne() throws {
        let desk = try scratch("desk")
        defer { try? fm.removeItem(at: desk) }
        let real = desk.appendingPathComponent("Hades.app/Contents")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.supergiant.hades</string></dict></plist>
        """.utf8).write(to: real.appendingPathComponent("Info.plist"))

        #expect(throws: DesktopShortcut.ShortcutError.self) {
            try DesktopShortcut.make(name: "Hades", arguments: ["launch", "hades"],
                                     amphoraApp: nil, icon: nil, desktop: desk)
        }
        #expect(fm.fileExists(atPath: real.appendingPathComponent("Info.plist").path))
    }

    // MARK: - Deleting a game

    /// Epic names the record after the installation, not the game.
    @Test func findsAnEpicRecordByWhatItSays() throws {
        let root = try scratch("epic")
        defer { try? fm.removeItem(at: root) }
        let empty = try bottle(in: root)
        let records = empty.url.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests")
        try fm.createDirectory(at: records, withIntermediateDirectories: true)
        func record(_ guid: String, app: String) throws {
            try Data("""
            {"AppName": "\(app)", "DisplayName": "\(app)", "InstallLocation": "C:\\\\Games\\\\\(app)",
             "InstallSize": 1, "LaunchExecutable": "a.exe", "MainWindowProcessName": ""}
            """.utf8).write(to: records.appendingPathComponent("\(guid).item"))
        }
        try record("944DFE1E140E1BEC5C9BC98C4A430773", app: "Heather")
        try record("0A0A0A0A0A0A0A0A0A0A0A0A0A0A0A0A", app: "Other")

        let found = GameRemoval.manifest(of: game("Red Dead Redemption 2", store: .epic, appID: nil,
                                                   epic: "Heather", at: nil), in: empty)
        #expect(found?.lastPathComponent == "944DFE1E140E1BEC5C9BC98C4A430773.item")
    }

    /// A Steam record with no `installdir` resolves to the library's `common`
    /// folder, which is every game in it.
    @Test func refusesToDeleteMoreThanOneGamesFolder() throws {
        let root = try scratch("common")
        defer { try? fm.removeItem(at: root) }
        let common = root.appendingPathComponent("Steam/drive_c/Program Files (x86)/Steam/steamapps/common")
        let other = common.appendingPathComponent("Other Game")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let broken = game("Broken", appID: 7, at: common)
        let held = try bottle(in: root, games: [broken, game("Other Game", appID: 8, at: other)])

        #expect(throws: GameRemoval.RemovalError.self) {
            try GameRemoval.remove(broken, in: held, confirmed: true, log: { _ in })
        }
        #expect(fm.fileExists(atPath: other.path))
        #expect(GameRemoval.refusal(toDelete: held.url.appendingPathComponent("drive_c"), of: broken, in: held) != nil)
        #expect(GameRemoval.refusal(toDelete: other, of: held.games[1], in: held) == nil)
    }

    // MARK: - Engines and versions

    @Test func anEmptyEngineSpecIsUnknownNotACrash() {
        #expect(EngineCatalog.release(for: "") == nil)
        #expect(EngineCatalog.release(for: "@") == nil)
    }

    @Test func aStagingFolderIsNotAnInstalledEngine() throws {
        let root = try scratch("engines")
        defer { try? fm.removeItem(at: root) }
        let receipt = EngineReceipt(id: "whiskywine-3.1.1", backend: "whiskywine", version: "3.1.1",
                                    url: "https://example.invalid/a.tar.gz", sha256: "0",
                                    installedAt: "2026-01-01T00:00:00Z", wineBinary: "bin/wine", wineVersion: nil)
        for name in ["whiskywine-3.1.1", ".staging-whiskywine-3.1.1-ABCD"] {
            let dir = root.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(receipt).write(to: dir.appendingPathComponent(EngineReceipt.fileName))
        }
        #expect(EngineReceipt.installed(root: root).map(\.directory.lastPathComponent) == ["whiskywine-3.1.1"])
    }

    @Test func aPreReleaseSortsBelowItsRelease() {
        #expect(Version.compare("4.6.4-beta.1", "4.6.4") == .orderedAscending)
        #expect(Version.compare("4.6.4", "4.6.4-beta.1") == .orderedDescending)
        #expect(Version.compare("4.6.4-beta.1", "4.6.3") == .orderedDescending)
        #expect(Version.compare("4.6.4-beta.2", "4.6.4-beta.1") == .orderedDescending)
        #expect(Version.compare("3.0-3", "3.0-2") == .orderedDescending)
    }

    // MARK: - Recipes

    @Test func aNumberTooLargeForIntIsNotOne() {
        #expect(JSONValue.double(1.0e30).intValue == nil)
        #expect(JSONValue.double(.infinity).intValue == nil)
        #expect(JSONValue.double(292030).intValue == 292030)
        #expect(JSONValue.int(7).intValue == 7)
    }

    @Test func aRecipesPathStaysInsideItsBottle() throws {
        let root = try scratch("confine")
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("Library/steamapps/common/Game")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        let held = try bottle(in: root, games: [game("Game", at: library)])

        #expect(throws: Never.self) { try RecipeApplier.confined(#"C:\Program Files\Game\shim.dll"#, in: held) }
        // A game in a library outside the prefix is still that bottle's game.
        #expect(throws: Never.self) { try RecipeApplier.confined("Z:" + library.path + "/shim.dll", in: held) }
        for escape in [#"C:\..\..\LaunchAgents\shim.plist"#, "Z:/Users/Shared/shim.plist", #"Q:\nowhere\x.dll"#] {
            #expect(throws: RecipeApplier.ApplyError.self, "\(escape)") {
                try RecipeApplier.confined(escape, in: held)
            }
        }
    }

    // MARK: - Bottles

    @Test func aBottlesOwnVariablesCannotMoveThePrefix() throws {
        let root = try scratch("env")
        defer { try? fm.removeItem(at: root) }
        var config = AmphoraBottleConfig(name: "Steam", engineID: "whiskywine-3.1.1", backend: "whiskywine",
                                         engineVersion: "3.1.1", createdAt: "2026-01-01T00:00:00Z")
        config.environment = ["WINEPREFIX": "/tmp/elsewhere", "DXVK_HUD": "fps"]
        try config.write(to: root)

        let env = BottleManager.environment(prefix: root)
        #expect(env["WINEPREFIX"] == root.path)
        #expect(env["DXVK_HUD"] == "fps")
    }

    /// Which runtime DLLs still need a load order: the ones the bottle says
    /// nothing about. One somebody set to something else stays theirs.
    @Test func asksForMicrosoftsRuntimeOnlyWhereNothingIsSet() throws {
        let root = try scratch("vcrun")
        defer { try? fm.removeItem(at: root) }
        #expect(VCRuntime.unset(prefix: root) == VCRuntime.dlls, "no user.reg yet: all of them")

        try Data("""
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\DllOverrides] 1797244199
        #time=1dd8bb611e08440
        "msvcp140"="native,builtin"
        "VCRUNTIME140"="builtin"

        [Software\\\\Wine\\\\AppDefaults\\\\steam.exe\\\\DllOverrides] 1797243818
        "msvcp140_2"="native,builtin"
        """.utf8).write(to: root.appendingPathComponent("user.reg"))

        let unset = VCRuntime.unset(prefix: root)
        #expect(!unset.contains("msvcp140"))
        #expect(!unset.contains("vcruntime140"), "set by someone, in whatever case, and left alone")
        #expect(unset.contains("msvcp140_2"), "one program's own override is not the bottle's")
        #expect(unset.count == VCRuntime.dlls.count - 2)
    }

    @Test func onlyADeadCreationCountsAsAbandoned() throws {
        let root = try scratch("marker")
        defer { try? fm.removeItem(at: root) }
        let marker = root.appendingPathComponent(".creating-Steam")
        #expect(!BottleManager.abandoned(marker), "no marker means nobody said it was theirs")

        try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: marker)
        #expect(!BottleManager.abandoned(marker), "this process is still running")

        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try gone.run()
        gone.waitUntilExit()
        try Data(String(gone.processIdentifier).utf8).write(to: marker)
        #expect(BottleManager.abandoned(marker))
    }
}
