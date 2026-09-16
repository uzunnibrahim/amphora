import Foundation
import Testing
@testable import AmphoraKit

@Suite("Recipe exporter")
struct RecipeExporterTests {
    private let fm = FileManager.default

    private struct Rig {
        let root: URL
        let bottle: Bottle
        let engine: (receipt: EngineReceipt, directory: URL)
        let game: InstalledGame
    }

    /// A bottle shaped like the real one: the game's overrides and the Steam
    /// client's in the same registry, the engine's DXVK in system32, and a
    /// config file with the backup apply left beside it.
    private func rig(kind: Bottle.Kind = .amphora, withGameFolder: Bool = true,
                     withSteamClient: Bool = true) throws -> Rig {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-export-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Bottles/Steam")
        let steam = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        let gameDir = steam.appendingPathComponent("steamapps/common/Test Game")
        try fm.createDirectory(at: gameDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        fm.createFile(atPath: gameDir.appendingPathComponent("bin/testgame.exe").path, contents: Data())
        if withSteamClient { fm.createFile(atPath: steam.appendingPathComponent("steam.exe").path, contents: Data()) }
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")

        // The game's config, and the shipped file beside it.
        try Data(#"{"renderer": "DirectX 11", "other": "keep"}"#.utf8)
            .write(to: gameDir.appendingPathComponent("settings.json"))
        try Data(#"{"renderer": "DirectX 12", "other": "keep"}"#.utf8)
            .write(to: gameDir.appendingPathComponent("settings.json.amphora-backup"))

        let registry = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\testgame.exe\\\\DllOverrides] 1789409050
        #time=1dd44737184f53c
        "d3d11"="native,builtin"
        "d3d12"=""

        [Software\\\\Wine\\\\AppDefaults\\\\steam.exe\\\\DllOverrides] 1789393913
        "dxgi"="native,builtin"
        """
        try Data(registry.utf8).write(to: prefix.appendingPathComponent("user.reg"))

        let engineDirectory = root.appendingPathComponent("Engines/whiskywine-3.1.1")
        let dxvk = engineDirectory.appendingPathComponent("Libraries/DXVK/x64")
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        try fm.createDirectory(at: dxvk, withIntermediateDirectories: true)
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)
        for name in ["d3d11.dll", "d3d10core.dll"] {
            try Data("dxvk-\(name)".utf8).write(to: dxvk.appendingPathComponent(name))
            try Data("dxvk-\(name)".utf8).write(to: system32.appendingPathComponent(name))
        }

        let receipt = EngineReceipt(id: "whiskywine-3.1.1", backend: "whiskywine", version: "3.1.1",
                                    url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                                    installedAt: "2026-09-15T00:00:00Z",
                                    wineBinary: "Libraries/Wine/bin/wine", wineVersion: "wine-11.0")
        let game = InstalledGame(store: .steam, name: "Test Game", steamAppID: 480, epicAppName: nil,
                                 installURL: withGameFolder ? gameDir : root.appendingPathComponent("gone"),
                                 installWindowsPath: #"C:\Program Files (x86)\Steam\steamapps\common\Test Game"#,
                                 sizeBytes: 61_485_054_128, launchExecutable: nil, gameProcess: nil,
                                 downloadIncomplete: false)
        let bottle = Bottle(name: "Steam", url: prefix, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [game], kind: kind, engineID: receipt.id)
        return Rig(root: root, bottle: bottle, engine: (receipt, engineDirectory), game: game)
    }

    @Test func writesWhatTheBottleHoldsAndNothingElse() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let export = try RecipeExporter.export(bottle: r.bottle, engine: r.engine.receipt,
                                               engineDirectory: r.engine.directory, game: r.game,
                                               launchArguments: ["--launcher-skip"], today: "2026-09-15")
        #expect(export.id == "test-game")
        let yaml = export.yaml
        #expect(yaml.contains("backend: whiskywine"))
        #expect(yaml.contains("stack: dxvk"), "system32 holds the engine's own DXVK")
        #expect(yaml.contains("disk_gb: 62"))
        #expect(yaml.contains("- scope: app:testgame.exe"))
        #expect(yaml.contains(#"d3d12: """#), "a disabled DLL is part of the setup")
        #expect(!yaml.contains("steam.exe"), "the Steam client's overrides belong to the bottle, not to this game")
        #expect(yaml.contains(#"pointer: "/renderer""#))
        #expect(yaml.contains(#"from: "DirectX 12""#))
        #expect(yaml.contains(#"to: "DirectX 11""#))
        #expect(yaml.contains("kind: steam_app") && yaml.contains("steam_appid: 480"))
        #expect(yaml.contains(#"- "--launcher-skip""#))

        // Export checks this itself; the guarantee is worth its own assertion.
        let findings = RecipeVerifier(today: DateComponents(year: 2026, month: 9, day: 15))
            .verify(text: yaml, fileName: "test-game.yaml")
        #expect(!findings.contains { $0.severity == .error }, "\(findings.map(\.message))")
        #expect(findings.contains { $0.message.contains("unverified claim") }, "an exported recipe is never stable")
    }

    /// A prefix that reports Windows 10 is a prefix nobody changed, so there is
    /// nothing for a recipe to ask for.
    @Test func recordsAWindowsVersionOnlyWhenItIsNotTheDefault() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        func export() throws -> String {
            try RecipeExporter.export(bottle: r.bottle, engine: r.engine.receipt,
                                      engineDirectory: r.engine.directory, game: r.game, today: "2026-09-15").yaml
        }
        func writeBuild(_ build: String) throws {
            let registry = """
            WINE REGISTRY Version 2

            [Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion] 1789393385
            "CurrentBuild"="\(build)"
            """
            try Data(registry.utf8).write(to: r.bottle.url.appendingPathComponent("system.reg"))
        }

        #expect(try !export().contains("windows_version"), "no registry to read")
        try writeBuild("22000")
        #expect(try export().contains("windows_version: win11"))
        try writeBuild("19045")
        let ten = try export()
        #expect(!ten.contains("windows_version"))
        #expect(ten.contains("reports Windows 10"))
    }

    @Test func writesTheBottlesVariablesIntoTheRecipe() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        var config = AmphoraBottleConfig(name: "Steam", engineID: r.engine.receipt.id, backend: "whiskywine",
                                         engineVersion: "3.1.1", createdAt: "2026-09-15T00:00:00Z")
        config.environment = ["DXVK_HUD": "fps", "lowercase": "ignored"]
        try config.write(to: r.bottle.url)

        let yaml = try RecipeExporter.export(bottle: r.bottle, engine: r.engine.receipt,
                                             engineDirectory: r.engine.directory, game: r.game,
                                             today: "2026-09-15").yaml
        #expect(yaml.contains("  env:"))
        #expect(yaml.contains(#"    DXVK_HUD: "fps""#))
        #expect(!yaml.contains("    lowercase:"), "the schema names variables in upper case")
        #expect(yaml.contains("cannot name"), "and says so rather than dropping it silently")
    }

    /// An Epic manifest names the executable and the process the game runs as,
    /// so its recipe can start the game directly instead of through a client.
    @Test func anEpicGameGetsAnExeTargetFromItsManifest() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let game = InstalledGame(store: .epic, name: "Test Game", steamAppID: nil, epicAppName: "Heather",
                                 installURL: r.game.installURL, installWindowsPath: r.game.installWindowsPath,
                                 sizeBytes: r.game.sizeBytes, launchExecutable: "bin/testgame.exe",
                                 gameProcess: "testgame.exe", downloadIncomplete: false)
        let bottle = Bottle(name: r.bottle.name, url: r.bottle.url, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [game], kind: .amphora, engineID: r.engine.receipt.id)

        let yaml = try RecipeExporter.export(bottle: bottle, engine: r.engine.receipt,
                                             engineDirectory: r.engine.directory, game: game,
                                             today: "2026-09-15").yaml
        #expect(yaml.contains("- store: epic"))
        #expect(yaml.contains(#"epic_app_name: "Heather""#))
        #expect(yaml.contains("kind: exe"))
        #expect(yaml.contains(#"exe: "$GAME_DIR/bin/testgame.exe""#))
        #expect(yaml.contains(#"main_process: "testgame.exe""#))
        #expect(!yaml.contains("steam_app"))
    }

    @Test func refusesWhatItCannotRead() throws {
        let crossover = try rig(kind: .crossover)
        defer { try? fm.removeItem(at: crossover.root) }
        #expect(throws: RecipeExporter.ExportError.self) {
            try RecipeExporter.export(bottle: crossover.bottle, engine: crossover.engine.receipt,
                                      engineDirectory: crossover.engine.directory, game: crossover.game)
        }

        let missing = try rig(withGameFolder: false)
        defer { try? fm.removeItem(at: missing.root) }
        #expect(throws: RecipeExporter.ExportError.self) {
            try RecipeExporter.export(bottle: missing.bottle, engine: missing.engine.receipt,
                                      engineDirectory: missing.engine.directory, game: missing.game)
        }
    }

    /// Wine writes these files with `\\` for a backslash and `\x` plus hex for
    /// anything non-ASCII; the fixture is a real CrossOver 26.3 user.reg.
    @Test func readsWineRegistryEscapes() throws {
        let text = try String(contentsOf: TestPaths.fixture("registry/cx26.3-user-excerpt.reg"), encoding: .utf8)
        let sections = WineRegistry.parse(text)
        #expect(sections[#"Software\Wine\Mac Driver"#]?["AllowSetGamma"] == .dword(0))
        #expect(sections[#"Software\Wine\Fonts\Replacements"#]?["@MS Gothic"] == .string("@ヒラギノ角ゴ Pro W3"))
    }

    /// `@=` is a key's unnamed value, and keys are case-insensitive: Steam
    /// registers Shell\Open\Command, Epic shell\open\command.
    @Test func readsADefaultValueAndSplitsTheHandlerCommand() throws {
        let sections = WineRegistry.parse("""
        [Software\\\\Classes\\\\steam\\\\Shell\\\\Open\\\\Command] 1789393416
        @="\\\"C:\\\\Steam\\\\steam.exe\\\" -- \\\"%1\\\""
        """)
        let value = try #require(WineRegistry.find(#"software\classes\steam\shell\open\command"#, in: sections)?[WineRegistry.defaultName])
        #expect(value == .string(#""C:\Steam\steam.exe" -- "%1""#))
        guard case .string(let command) = value else { return }
        #expect(WindowsCommand.split(command) == [#"C:\Steam\steam.exe"#, "--", "%1"])
        #expect(WindowsCommand.split(#""one arg" two"#) == ["one arg", "two"])
    }

    @Test func slugsAGameNameIntoARecipeId() {
        #expect(RecipeExporter.slug("The Witcher 3: Wild Hunt - Complete Edition") == "the-witcher-3-wild-hunt-complete-edition")
        #expect(RecipeExporter.slug("Anno 117: Pax Romana") == "anno-117-pax-romana")
        #expect(RecipeExporter.slug("???") == "exported-recipe")
    }
}

extension RecipeExporterTests {
    /// A bottle can hold a game without holding the client that installed it --
    /// the acceptance run for a clean prefix is exactly that shape. The appid
    /// belongs to the game, so it is still written; what is missing is any
    /// evidence that it starts.
    @Test func recordsASteamTargetEvenWithoutTheClientButCallsItUnverified() throws {
        let r = try rig(withSteamClient: false)
        defer { try? FileManager.default.removeItem(at: r.root) }
        let export = try RecipeExporter.export(bottle: r.bottle, engine: r.engine.receipt,
                                               engineDirectory: r.engine.directory, game: r.game)
        #expect(export.yaml.contains("kind: steam_app"))
        #expect(export.yaml.contains("steam_appid: 480"))
        #expect(export.yaml.contains("- path: launch.target"))
        #expect(!export.yaml.contains("no launch target"))

        // With the client there, the same target carries no such caveat.
        let withClient = try rig()
        defer { try? FileManager.default.removeItem(at: withClient.root) }
        let second = try RecipeExporter.export(bottle: withClient.bottle, engine: withClient.engine.receipt,
                                               engineDirectory: withClient.engine.directory, game: withClient.game)
        #expect(second.yaml.contains("kind: steam_app"))
        #expect(!second.yaml.contains("- path: launch.target"))
    }
}
