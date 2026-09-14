import Foundation
import Testing
@testable import AmphoraKit

@Suite("Launch")
struct LaunchTests {
    /// Shaped like the real `ps -axww -o pid=,command=` output during the first
    /// RDR2 run: Windows argv[0] with spaces and either separator, next to native
    /// processes -- including the Mac Epic launcher, which must never match.
    let psOutput = #"""
      501 /Applications/Epic Games Launcher.app/Contents/MacOS/EpicGamesLauncher-Mac-Shipping
    16866 /Applications/CrossOver.app/Contents/SharedSupport/CrossOver/lib/wine/../../bin/wineserver
    16941 C:\Program Files\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe C:/Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe -forwarduri
    17077 C:/Program Files/Epic Games/RedDeadRedemption2/PlayRDR2.exe -AUTH_PASSWORD=secret -epicusername=someone
    17182 C:\Program Files\Epic Games\RedDeadRedemption2\RDR2.exe -AUTH_PASSWORD=secret
    """#

    @Test func parsesOnlyWindowsProcessesAndDropsArguments() {
        let processes = WineProcesses.parse(psOutput: psOutput)
        #expect(processes.map(\.pid) == [16941, 17077, 17182])
        #expect(processes.map(\.exeName) == ["EpicGamesLauncher.exe", "PlayRDR2.exe", "RDR2.exe"])
        #expect(!processes.contains { $0.windowsPath.contains("AUTH") || $0.windowsPath.contains("someone") })
    }

    @Test func mainProcessMatchIsExactButKillMatchIsSubstring() {
        let processes = WineProcesses.parse(psOutput: psOutput)
        #expect(WineProcesses.named("RDR2.exe", in: processes).map(\.pid) == [17182])
        #expect(WineProcesses.matching("rdr2", in: processes).map(\.pid) == [17077, 17182])
        #expect(WineProcesses.matching("EpicGamesLauncher", in: processes).map(\.pid) == [16941])
    }

    @Test func variablesResolveByPositionSoLongerNamesSurvive() throws {
        let vars = ["PROGRAM_FILES": #"C:\Program Files"#, "PROGRAM_FILES_X86": #"C:\Program Files (x86)"#]
        #expect(try LaunchPlan.resolve("$PROGRAM_FILES_X86/Steam/steam.exe", variables: vars, field: "f") == #"C:\Program Files (x86)/Steam/steam.exe"#)
        #expect(try LaunchPlan.resolve("${PROGRAM_FILES}/x", variables: vars, field: "f") == #"C:\Program Files/x"#)
        #expect(throws: LaunchPlan.LaunchError.self) { try LaunchPlan.resolve("$GAME_DIR/x", variables: vars, field: "f") }
    }

    // MARK: - Planning against a bottle laid out from the real fixtures

    private struct Rig {
        let root: URL
        let bottle: Bottle
        let engine: EngineInstall
        let system: SystemInfo
    }

    private func rig(environment: [String: String] = [:], createTarget: Bool = true) throws -> Rig {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-launch-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Epic Games Store")
        let manifests = prefix.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests")
        try fm.createDirectory(at: manifests, withIntermediateDirectories: true)
        try fm.copyItem(at: TestPaths.fixture("epic/944DFE1E140E1BEC5C9BC98C4A430773.item"),
                        to: manifests.appendingPathComponent("944DFE1E140E1BEC5C9BC98C4A430773.item"))
        try fm.copyItem(at: TestPaths.fixture("crossover/cxbottle-excerpt.conf"), to: prefix.appendingPathComponent("cxbottle.conf"))
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
        if createTarget {
            let game = prefix.appendingPathComponent("drive_c/Program Files/Epic Games/RedDeadRedemption2")
            try fm.createDirectory(at: game, withIntermediateDirectories: true)
            fm.createFile(atPath: game.appendingPathComponent("PlayRDR2.exe").path, contents: Data())
        }

        let scanned = try #require(BottleScanner.scan(root: root).first)
        var env = scanned.environment
        env.merge(environment) { $1 }
        let bottle = Bottle(name: scanned.name, url: scanned.url, template: scanned.template, version: scanned.version,
                            wineArch: scanned.wineArch, environment: env, games: scanned.games)
        let engine = EngineInstall(
            name: "CrossOver", backend: "crossover", appURL: URL(fileURLWithPath: "/Applications/CrossOver.app"),
            bundleVersion: "26.3", engineVersion: "26.3.0", wineBinary: URL(fileURLWithPath: "/bin/echo"),
            graphics: [GraphicsComponent(stack: "d3dmetal", present: true, evidence: "test"),
                       GraphicsComponent(stack: "dxmt", present: true, evidence: "test")])
        let system = SystemInfo(macOSVersion: "26.6.2", model: nil, cpuBrand: "Apple M4 Pro", chip: "m4-pro", memoryGiB: 24,
                                isAppleSilicon: true, runningTranslated: false, rosettaInstalled: true,
                                rosettaDaemonRunning: true, freeDiskBytes: nil)
        return Rig(root: root, bottle: bottle, engine: engine, system: system)
    }

    private let rdr2 = """
    schema: 1
    id: red-dead-redemption-2
    game: { name: "Red Dead Redemption 2", stores: [{ store: epic, epic_app_name: Heather }] }
    requires: { engine: { backend: crossover }, graphics: { stack: d3dmetal, d3d_feature_level: d3d12 } }
    launch:
      pre:
        - { kind: kill_process, match: "RockstarService" }
        - { kind: sleep, seconds: 1, condition: "engine.version < 26.0" }
      target: { kind: exe, exe: "$PROGRAM_FILES/Epic Games/RedDeadRedemption2/PlayRDR2.exe", main_process: RDR2.exe }
    sources: [{ claim: c, accessed_on: "2026-09-14" }]
    """

    @Test func plansTheRealRDR2Launch() throws {
        let r = try rig()
        defer { try? FileManager.default.removeItem(at: r.root) }
        let plan = try LaunchPlan.make(recipe: YAMLLoader.load(rdr2), engines: [r.engine], bottles: [r.bottle], system: r.system)

        #expect(plan.target.windowsPath == #"C:\Program Files\Epic Games\RedDeadRedemption2\PlayRDR2.exe"#)
        #expect(plan.target.mainProcess == "RDR2.exe")
        #expect(plan.preSteps == [
            .killProcess(match: "RockstarService"),
            .skipped(kind: "sleep", reason: "condition `engine.version < 26.0` is false here"),
        ])
        #expect(plan.notes.contains { $0.contains("Auto") })

        let launcher = Launcher(plan: plan, options: .init(), log: { _ in })
        #expect(launcher.targetArguments() == ["--bottle", "Epic Games Store", "--no-gui", "--no-wait", "--",
                                                #"C:\Program Files\Epic Games\RedDeadRedemption2\PlayRDR2.exe"#])
    }

    @Test func refusesABottleThatForcesAnotherStack() throws {
        let r = try rig(environment: ["CX_GRAPHICS_BACKEND": "dxmt"])
        defer { try? FileManager.default.removeItem(at: r.root) }
        #expect(throws: LaunchPlan.LaunchError.self) {
            try LaunchPlan.make(recipe: YAMLLoader.load(rdr2), engines: [r.engine], bottles: [r.bottle], system: r.system)
        }
    }

    @Test func refusesAMissingTargetFile() throws {
        let r = try rig(createTarget: false)
        defer { try? FileManager.default.removeItem(at: r.root) }
        #expect(throws: LaunchPlan.LaunchError.self) {
            try LaunchPlan.make(recipe: YAMLLoader.load(rdr2), engines: [r.engine], bottles: [r.bottle], system: r.system)
        }
    }

    @Test func refusesStoreURLTargets() throws {
        let r = try rig()
        defer { try? FileManager.default.removeItem(at: r.root) }
        let storeURL = rdr2.replacingOccurrences(
            of: #"target: { kind: exe, exe: "$PROGRAM_FILES/Epic Games/RedDeadRedemption2/PlayRDR2.exe", main_process: RDR2.exe }"#,
            with: #"target: { kind: store_url, url: "steam://rungameid/1" }"#)
        #expect(throws: LaunchPlan.LaunchError.self) {
            try LaunchPlan.make(recipe: YAMLLoader.load(storeURL), engines: [r.engine], bottles: [r.bottle], system: r.system)
        }
    }

    /// Dry run must not start or stop anything; /bin/echo stands in for wine
    /// and would print if it were called.
    @Test func dryRunRunsNothing() throws {
        let r = try rig()
        defer { try? FileManager.default.removeItem(at: r.root) }
        let plan = try LaunchPlan.make(recipe: YAMLLoader.load(rdr2), engines: [r.engine], bottles: [r.bottle], system: r.system)
        var options = Launcher.Options()
        options.dryRun = true
        #expect(try Launcher(plan: plan, options: options, log: { _ in }).run() == .dryRun)
    }
}
