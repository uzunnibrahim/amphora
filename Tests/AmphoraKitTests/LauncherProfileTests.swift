import Foundation
import Testing
@testable import AmphoraKit

@Suite("Launcher fixes")
struct LauncherProfileTests {
    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A PE-shaped file: 0x40 bytes of padding, then 16 marker bytes.
    private func writePE(_ url: URL, builtin: Bool) throws {
        var data = Data(repeating: 0, count: 0x40)
        data.append(builtin ? Data("Wine builtin DLL".utf8) : Data(repeating: 0x41, count: 16))
        data.append(Data(repeating: 0, count: 64))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    @Test func steamAndEpicProfilesCoverTheirUIHelpers() throws {
        let steam = try #require(LauncherProfile.forStore("steam"))
        #expect(steam.executables.contains("steamwebhelper.exe"), "Steam draws its window in steamwebhelper")
        #expect(steam.environment["STEAM_DISABLE_CEF_SANDBOX"] == "1")
        let epic = try #require(LauncherProfile.forStore("epic"))
        #expect(epic.helpers == ["EpicWebHelper.exe"])
        #expect(LauncherProfile.forStore("gog") == nil)
    }

    @Test func macOSFixesFollowWhiskysVersionGates() {
        let old = LauncherProfile.macOSFixes(version: "15.2")
        #expect(old["CEF_DISABLE_SANDBOX"] == "1")
        #expect(old["MTL_DEBUG_LAYER"] == nil)
        let current = LauncherProfile.macOSFixes(version: "26.6.2")
        #expect(current["MTL_DEBUG_LAYER"] == "0")
        #expect(current["WINEFSYNC"] == "0")
        #expect(current["STEAM_RUNTIME"] == "0")
        #expect(current["WINE_MACH_PORT_TIMEOUT"] == "30000")
        #expect(LauncherProfile.macOSFixes(version: "15.4")["WINE_CPU_TOPOLOGY"] == "8:8")
        #expect(LauncherProfile.macOSFixes(version: "15.4")["WINE_MACH_PORT_TIMEOUT"] == nil, "15.4.1 fixes start at 15.4.1")
    }

    @Test func builtinMarkerIsDetected() throws {
        let dir = try tempDir("pe")
        defer { try? FileManager.default.removeItem(at: dir) }
        try writePE(dir.appendingPathComponent("builtin.dll"), builtin: true)
        try writePE(dir.appendingPathComponent("native.dll"), builtin: false)
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("short.dll"))
        #expect(!GraphicsLayers.isNativePE(dir.appendingPathComponent("builtin.dll")))
        #expect(GraphicsLayers.isNativePE(dir.appendingPathComponent("native.dll")))
        #expect(!GraphicsLayers.isNativePE(dir.appendingPathComponent("short.dll")), "unreadable counts as not native")
    }

    @Test func helpersGetNVAPIDisabledAndD3D12IsOff() throws {
        let writes = GraphicsLayers.registryWrites(for: try #require(LauncherProfile.forStore("steam")))
        #expect(writes.contains { $0.key.hasSuffix(#"AppDefaults\steamwebhelper.exe\DllOverrides"#) && $0.name == "nvapi64" && $0.data.isEmpty })
        #expect(!writes.contains { $0.key.contains(#"\steam.exe\"#) && $0.name == "nvapi64" }, "the client itself keeps nvapi64")
        #expect(writes.contains { $0.key.contains(#"\steam.exe\"#) && $0.name == "d3d12" && $0.data.isEmpty })
        #expect(writes.filter { $0.name == "d3d11" }.allSatisfy { $0.data == "native,builtin" })
    }

    @Test func gameProfileGetsDXVKButKeepsNVAPI() {
        let writes = GraphicsLayers.registryWrites(for: .game(executables: ["witcher3.exe"]))
        #expect(writes.count == GraphicsLayers.dxvkOverrides.count)
        #expect(writes.allSatisfy { $0.key == #"HKCU\Software\Wine\AppDefaults\witcher3.exe\DllOverrides"# })
        #expect(!writes.contains { $0.name == "nvapi64" }, "games may ask nvapi64 about the GPU")
    }

    @Test func deployCopiesDXVKBacksUpAndMovesAStaleNativeDXGI() throws {
        let root = try tempDir("deploy")
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = root.appendingPathComponent("DXVK")
        try writePE(payload.appendingPathComponent("x64/d3d11.dll"), builtin: false)
        try writePE(payload.appendingPathComponent("x32/d3d11.dll"), builtin: false)
        let prefix = root.appendingPathComponent("Bottle")
        try writePE(prefix.appendingPathComponent("drive_c/windows/system32/d3d11.dll"), builtin: true)   // Wine's fake
        try writePE(prefix.appendingPathComponent("drive_c/windows/system32/dxgi.dll"), builtin: false)   // stale DXMT native
        try writePE(prefix.appendingPathComponent("drive_c/windows/syswow64/dxgi.dll"), builtin: true)    // Wine's own, stays

        let profile = try #require(LauncherProfile.forStore("epic"))
        var recorded: [String] = []
        let backup = try #require(try GraphicsLayers.deployDXVK(payload: payload, prefix: prefix, profile: profile,
                                                                regAdd: { key, name, data in recorded.append("\(key)|\(name)|\(data)") },
                                                                log: { _ in }))
        let fm = FileManager.default
        #expect(fm.contentsEqual(atPath: payload.appendingPathComponent("x64/d3d11.dll").path,
                                 andPath: prefix.appendingPathComponent("drive_c/windows/system32/d3d11.dll").path))
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("system32/d3d11.dll").path), "the original is kept")
        #expect(!fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/windows/system32/dxgi.dll").path))
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("system32/dxgi.dll").path))
        #expect(fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/windows/syswow64/dxgi.dll").path), "a builtin dxgi is Wine's own and stays")
        #expect(recorded.count == GraphicsLayers.registryWrites(for: profile).count)
        #expect(recorded.contains(#"HKCU\Software\Wine\AppDefaults\EpicWebHelper.exe\DllOverrides|nvapi64|"#))

        // Deploying again changes no files.
        var second: [String] = []
        let secondBackup = try GraphicsLayers.deployDXVK(payload: payload, prefix: prefix, profile: profile,
                                                         regAdd: { k, n, d in second.append(k + n + d) }, log: { _ in })
        #expect(secondBackup == nil, "nothing was replaced, so no backup was taken")
    }
}

@Suite("Epic install folder")
struct EpicInstallFolderTests {
    /// Epic refuses Program Files with DP-07, so a folder off the root is kept
    /// ready for the launcher's own install dialog.
    @Test func isMadeOnceAndSaysSoOnlyThen() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("amphora-games-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: prefix) }
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        let bottle = Bottle(name: "Epic", url: prefix, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")

        let said = Said()
        try StoreInstaller.prepareInstallFolder(in: bottle) { said.add($0) }
        #expect(fm.fileExists(atPath: prefix.appendingPathComponent("drive_c/Games").path))
        #expect(said.lines.count == 1)
        #expect(said.lines[0].contains(#"C:\Games"#))

        try StoreInstaller.prepareInstallFolder(in: bottle) { said.add($0) }
        #expect(said.lines.count == 1, "a folder that is already there is not news")
    }
}

/// Somewhere for a @Sendable log closure to put what it was told, on the one
/// thread these tests use.
private final class Said: @unchecked Sendable {
    private(set) var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
}

@Suite("Install folder permissions")
struct InstallFolderTests {
    private let fm = FileManager.default

    private func bottle(log: String) throws -> Bottle {
        let prefix = fm.temporaryDirectory.appendingPathComponent("amphora-perm-\(UUID().uuidString)/Epic")
        let logs = prefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/EpicGamesLauncher/Saved/Logs")
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path,
                                  withDestinationPath: "../drive_c")
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/Program Files/Epic Games"),
                               withIntermediateDirectories: true)
        try Data(log.replacingOccurrences(of: "\n", with: "\r\n").utf8)
            .write(to: logs.appendingPathComponent("EpicGamesLauncher.log"))
        return Bottle(name: "Epic", url: prefix, template: nil, version: nil, wineArch: nil,
                      environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")
    }

    /// The launcher names the folder when its install dialog opens. Amphora
    /// makes it then, because the check only passes for one that is already
    /// there with write for everyone.
    @Test func makesTheFolderTheDialogNames() throws {
        let made = try bottle(log: """
        LogCommunityPortalAppManager: PopulateInstallConfigFromCurrent: FINAL DestinationPath='C:/Program Files/Epic Games/RedDeadRedemption2'
        LogPortal: Error: FAlertReporter: Reporting Alert code: DP-07
        LogCommunityPortalAppManager: PopulateInstallConfigFromCurrent: FINAL DestinationPath='C:/Program Files/Epic Games/RiseoftheTombRaider'
        LogPortalPlatformSettingsManager: Warning: Failed to query the value type of DirectLinkingArgs, error code 2
        """)
        defer { try? fm.removeItem(at: made.url.deletingLastPathComponent()) }

        let folders = StoreInstaller.allowPendingInstalls(in: made)
        #expect(folders.map(\.lastPathComponent) == ["RedDeadRedemption2", "RiseoftheTombRaider"],
                "every game whose dialog has opened, not only the newest")
        for folder in folders {
            let mode = try #require(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber)
            #expect(mode.int16Value == 0o777, "0775 is what the launcher refuses")
        }
        // Once they are right there is nothing to report a second time.
        #expect(StoreInstaller.allowPendingInstalls(in: made).isEmpty)
    }

    @Test func saysNothingWhenNoDialogHasOpened() throws {
        let made = try bottle(log: "LogInit: AllCheckComplete SelfUpdate=1 SignedIn=1 RequiresRestart=0")
        defer { try? fm.removeItem(at: made.url.deletingLastPathComponent()) }
        #expect(StoreInstaller.allowPendingInstalls(in: made).isEmpty)
    }

    @Test func opensTheRootsAGameCanLandIn() throws {
        let made = try bottle(log: "nothing here")
        defer { try? fm.removeItem(at: made.url.deletingLastPathComponent()) }
        try StoreInstaller.allowInstallsInto(made) { _ in }
        for root in ["Games", "Program Files/Epic Games"] {
            let url = made.url.appendingPathComponent("drive_c/\(root)")
            let mode = try #require(try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
            #expect(mode.int16Value == 0o777, "\(root)")
        }
    }
}
