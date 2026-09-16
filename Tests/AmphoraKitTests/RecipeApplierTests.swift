import Foundation
import Testing
@testable import AmphoraKit

@Suite("Recipe applier")
struct RecipeApplierTests {
    private let fm = FileManager.default

    private struct Rig {
        let root: URL
        let bottle: Bottle
        let engine: (receipt: EngineReceipt, directory: URL)
        let game: InstalledGame
        let system: SystemInfo
        let config: URL
    }

    /// A bottle laid out like a real one: drive_c behind dosdevices, the game
    /// where its Steam manifest would put it, and the launcher config with the
    /// CRLF line endings the real file has.
    private func rig(withDXVK: Bool = true, backend: String = "whiskywine", kind: Bottle.Kind = .amphora) throws -> Rig {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-apply-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Bottles/Steam")
        let windowsGameDir = #"C:\Program Files (x86)\Steam\steamapps\common\The Witcher 3"#
        let gameDir = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/The Witcher 3")
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")

        let config = gameDir.appendingPathComponent("launcher-configuration.json")
        let shipped = "{\r\n    \"revision\": 3,\r\n    \"fallback\": \"DirectX 12\",\r\n"
            + "    \"executables\": [{ \"description\": \"DirectX 12\" }]\r\n}\r\n"
        try Data(shipped.utf8).write(to: config)

        let engineDirectory = root.appendingPathComponent("Engines/whiskywine-3.1.1")
        if withDXVK {
            let dxvk = engineDirectory.appendingPathComponent("Libraries/DXVK/x64")
            try fm.createDirectory(at: dxvk, withIntermediateDirectories: true)
            fm.createFile(atPath: dxvk.appendingPathComponent("d3d11.dll").path, contents: Data("dxvk".utf8))
        }
        let receipt = EngineReceipt(id: "whiskywine-3.1.1", backend: backend, version: "3.1.1",
                                    url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                                    installedAt: "2026-09-15T00:00:00Z",
                                    wineBinary: "Libraries/Wine/bin/wine", wineVersion: "wine-11.0")
        let game = InstalledGame(store: .steam, name: "The Witcher 3", steamAppID: 292030, epicAppName: nil,
                                 installURL: gameDir, installWindowsPath: windowsGameDir, sizeBytes: nil,
                                 launchExecutable: nil, gameProcess: nil, downloadIncomplete: false)
        let bottle = Bottle(name: "Steam", url: prefix, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [game], kind: kind, engineID: receipt.id)
        let system = SystemInfo(macOSVersion: "26.6.2", model: nil, cpuBrand: "Apple M4 Pro", chip: "m4-pro",
                                memoryGiB: 24, isAppleSilicon: true, runningTranslated: false,
                                rosettaInstalled: true, rosettaDaemonRunning: true, freeDiskBytes: nil)
        return Rig(root: root, bottle: bottle, engine: (receipt, engineDirectory), game: game, system: system, config: config)
    }

    private let witcher = """
    schema: 1
    id: the-witcher-3-wild-hunt
    game: { name: "The Witcher 3", stores: [{ store: steam, steam_appid: 292030 }] }
    requires: { engine: { backend: whiskywine }, graphics: { stack: dxvk, d3d_feature_level: d3d11 } }
    prefix:
      registry:
        - { key: 'HKCU\\Software\\Wine\\Mac Driver', name: RetinaMode, value: "Y", type: REG_SZ }
      dll_overrides:
        - scope: "app:witcher3.exe"
          overrides:
            dxgi: "native,builtin"
            d3d12: ""
    game_files:
      - path: "$GAME_DIR/launcher-configuration.json"
        pointer: "/fallback"
        from: "DirectX 12"
        to: "DirectX 11"
        backup_as: "$GAME_DIR/launcher-configuration.json.amphora-backup"
        why: "DXVK carries no D3D12"
    launch: { target: { kind: steam_app, steam_appid: 292030, args: ["--launcher-skip"], main_process: witcher3.exe } }
    sources: [{ claim: c, accessed_on: "2026-09-15" }]
    """

    @Test func plansEveryChangeTheRecipeAsksFor() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let plan = try RecipeApplier.plan(recipe: YAMLLoader.load(witcher), bottle: r.bottle,
                                          engine: r.engine, game: r.game, system: r.system)

        #expect(plan.recipeID == "the-witcher-3-wild-hunt")
        #expect(plan.changes.count == 4)
        #expect(plan.actions.contains(.placeDXVK))
        #expect(plan.actions.contains(.registry(key: #"HKCU\Software\Wine\Mac Driver"#, name: "RetinaMode",
                                                value: "Y", type: "REG_SZ")))
        #expect(plan.actions.contains(.dllOverrides(key: #"HKCU\Software\Wine\AppDefaults\witcher3.exe\DllOverrides"#,
                                                    values: ["dxgi": "native,builtin", "d3d12": ""])))
        let edit = try #require(plan.actions.compactMap { action -> ApplyPlan.GameFileEdit? in
            if case .gameFile(let e) = action { return e }
            return nil
        }.first)
        #expect(edit.path == #"C:\Program Files (x86)\Steam\steamapps\common\The Witcher 3\launcher-configuration.json"#)
        #expect(edit.backupAs?.hasSuffix(".amphora-backup") == true)
    }

    @Test func refusesBottlesAndEnginesTheRecipeDoesNotFit() throws {
        let crossover = try rig(kind: .crossover)
        defer { try? fm.removeItem(at: crossover.root) }
        #expect(throws: RecipeApplier.ApplyError.self) {
            try RecipeApplier.plan(recipe: YAMLLoader.load(witcher), bottle: crossover.bottle,
                                   engine: crossover.engine, game: crossover.game, system: crossover.system)
        }

        let staging = try rig(backend: "wine-staging")
        defer { try? fm.removeItem(at: staging.root) }
        #expect(throws: RecipeApplier.ApplyError.self) {
            try RecipeApplier.plan(recipe: YAMLLoader.load(witcher), bottle: staging.bottle,
                                   engine: staging.engine, game: staging.game, system: staging.system)
        }

        // The recipe wants dxvk and this engine ships none.
        let bare = try rig(withDXVK: false)
        defer { try? fm.removeItem(at: bare.root) }
        #expect(throws: RecipeApplier.ApplyError.self) {
            try RecipeApplier.plan(recipe: YAMLLoader.load(witcher), bottle: bare.bottle,
                                   engine: bare.engine, game: bare.game, system: bare.system)
        }
    }

    @Test func aConditionThatIsFalseHereBecomesASkip() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let yaml = witcher.replacingOccurrences(
            of: "- scope: \"app:witcher3.exe\"",
            with: "- condition: \"engine.version < 3.0\"\n      scope: \"app:witcher3.exe\"")
        let plan = try RecipeApplier.plan(recipe: YAMLLoader.load(yaml), bottle: r.bottle,
                                          engine: r.engine, game: r.game, system: r.system)
        #expect(plan.changes.count == 3)
        #expect(plan.actions.contains { action in
            if case .skipped(let what, let reason) = action {
                return what.contains("witcher3.exe") && reason.contains("is false here")
            }
            return false
        })
    }

    /// The table and the writes come from Wine 11.0's own winecfg.
    @Test func windowsVersionsMatchWhatWinecfgWrites() throws {
        let seven = try #require(WindowsVersion.named("win7"))
        #expect(seven.writes.contains { $0.name == "CurrentBuild" && $0.data == "7601" })
        #expect(seven.writes.contains { $0.name == "CSDVersion" && $0.type == "REG_SZ" && $0.data == "Service Pack 1" })
        // MAKEWORD(service pack minor, service pack major) for 1.0.
        #expect(seven.writes.contains { $0.key.hasSuffix(#"Control\Windows"#) && $0.data == "256" })
        #expect(seven.removals.contains { $0.name == "UBR" }, "Windows 7 has no update build revision to write")

        let ten = try #require(WindowsVersion.named("win10"))
        #expect(ten.writes.contains { $0.name == "UBR" && $0.data == "5796" })
        #expect(!ten.removals.contains { $0.name == "UBR" })
        #expect(ten.removals.contains { $0.key == #"HKCU\Software\Wine"# && $0.name == "Version" },
                "a global setting clears winecfg's per-application override")
        #expect(WindowsVersion.named("win95") == nil, "only the NT-family versions the schema allows")
    }

    /// Variables are kept in the bottle, so every later run has them. Recipe
    /// variables are resolved; the value is otherwise left as written, because
    /// an environment value is not necessarily a path.
    @Test func aRecipesEnvironmentIsKeptInTheBottle() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let yaml = witcher.replacingOccurrences(
            of: "prefix:\n",
            with: "prefix:\n  env:\n    DXVK_HUD: \"fps\"\n    GAME_HOME: \"$GAME_DIR/save\"\n")
        let plan = try RecipeApplier.plan(recipe: YAMLLoader.load(yaml), bottle: r.bottle,
                                          engine: r.engine, game: r.game, system: r.system)
        #expect(plan.actions.contains(.environment([
            "DXVK_HUD": "fps",
            "GAME_HOME": #"C:\Program Files (x86)\Steam\steamapps\common\The Witcher 3/save"#,
        ])))
    }

    @Test func aRecipeCanSetTheWindowsVersion() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let yaml = witcher.replacingOccurrences(of: "prefix:\n", with: "prefix:\n  windows_version: win11\n")
        let plan = try RecipeApplier.plan(recipe: YAMLLoader.load(yaml), bottle: r.bottle,
                                          engine: r.engine, game: r.game, system: r.system)
        #expect(plan.actions.contains(.windowsVersion(WindowsVersion.named("win11")!)))
    }

    /// An artifact is usually one DLL inside a release archive, so the member
    /// has to come out of a zip or a tarball by name.
    @Test func pullsOneMemberOutOfAZipAndATarball() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-artifact-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let payload = root.appendingPathComponent("payload")
        try fm.createDirectory(at: payload.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: payload.appendingPathComponent("inner/file.dll"))

        func pack(_ tool: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.currentDirectoryURL = payload
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        try pack("/usr/bin/zip", ["-qr", root.appendingPathComponent("a.zip").path, "inner"])
        try pack("/usr/bin/tar", ["-czf", root.appendingPathComponent("a.tar.gz").path, "inner"])

        for archive in ["a.zip", "a.tar.gz"] {
            let staging = root.appendingPathComponent("out-\(archive)")
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let file = try RecipeApplier.extract(member: "inner/file.dll",
                                                 from: root.appendingPathComponent(archive), into: staging)
            #expect(try String(contentsOf: file, encoding: .utf8) == "hello", "from \(archive)")
        }

        let staging = root.appendingPathComponent("out-missing")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        #expect(throws: RecipeApplier.ApplyError.self) {
            try RecipeApplier.extract(member: "inner/absent.dll", from: root.appendingPathComponent("a.zip"), into: staging)
        }
    }

    @Test func plansAnArtifactWithItsHashAndDestination() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let yaml = witcher + """


        artifacts:
          - id: shim
            url: "https://example.invalid/shim.zip"
            sha256: "\(String(repeating: "a", count: 64))"
            archive_member: "bin/shim.dll"
            install_to: "$GAME_DIR/bin/x64/shim.dll"
            backup_original_as: "shim_orig.dll"
        """
        let plan = try RecipeApplier.plan(recipe: YAMLLoader.load(yaml), bottle: r.bottle,
                                          engine: r.engine, game: r.game, system: r.system)
        let artifact = try #require(plan.actions.compactMap { action -> ApplyPlan.Artifact? in
            if case .artifact(let a) = action { return a }
            return nil
        }.first)
        #expect(artifact.id == "shim")
        #expect(artifact.installTo == #"C:\Program Files (x86)\Steam\steamapps\common\The Witcher 3\bin\x64\shim.dll"#)
        #expect(artifact.archiveMember == "bin/shim.dll")
        #expect(artifact.backupOriginalAs == "shim_orig.dll")
    }

    @Test func editsOnlyTheNamedValueAndKeepsTheRestByteForByte() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        let before = try Data(contentsOf: r.config)

        #expect(try JSONFileEdit.apply(at: r.config, pointer: "/fallback", from: "DirectX 12", to: "DirectX 11"))
        let after = try String(contentsOf: r.config, encoding: .utf8)
        #expect(after.contains("\"fallback\": \"DirectX 11\""))
        #expect(after.contains("\"description\": \"DirectX 12\""), "the executable's own name is not the fallback")
        #expect(after.contains("\r\n"), "CRLF line endings survive")
        #expect(try Data(contentsOf: r.config).count == before.count)

        // Running it again is not an error and changes nothing.
        #expect(try JSONFileEdit.apply(at: r.config, pointer: "/fallback", from: "DirectX 12", to: "DirectX 11") == false)
    }

    @Test func refusesAValueItDoesNotRecogniseOrCannotPlace() throws {
        let r = try rig()
        defer { try? fm.removeItem(at: r.root) }
        try Data("{\"fallback\": \"Vulkan\"}".utf8).write(to: r.config)
        #expect(throws: RecipeApplier.ApplyError.self) {
            try JSONFileEdit.apply(at: r.config, pointer: "/fallback", from: "DirectX 12", to: "DirectX 11")
        }

        // Two places carry the same key and value, so there is nothing to guess with.
        try Data("{\"a\":{\"k\":\"x\"},\"b\":{\"k\":\"x\"}}".utf8).write(to: r.config)
        #expect(throws: RecipeApplier.ApplyError.self) {
            try JSONFileEdit.apply(at: r.config, pointer: "/a/k", from: "x", to: "y")
        }
    }

    @Test func readsPointersThroughObjectsAndArrays() throws {
        let object = try JSONSerialization.jsonObject(with: Data(#"{"a":[{"b":"c"}],"d~e":"f"}"#.utf8))
        #expect(JSONFileEdit.value(at: "/a/0/b", in: object) == "c")
        #expect(JSONFileEdit.value(at: "/a/1/b", in: object) == nil)
        #expect(JSONFileEdit.value(at: "/d~0e", in: object) == "f")
    }
}
