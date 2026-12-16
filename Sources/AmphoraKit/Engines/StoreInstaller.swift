import Foundation

/// A store's official Windows client, installed into an Amphora bottle so the
/// user can sign in and download games the way the store intends. Amphora
/// never downloads game files itself.
public struct StoreClient: Sendable, Equatable {
    public enum Method: Sendable, Equatable {
        /// An .exe installer run with these arguments.
        case exe(arguments: [String])
        /// An .msi package handed to Wine's msiexec with these arguments.
        case msi(arguments: [String])
    }

    public let id: String
    public let displayName: String
    public let installerURL: URL
    public let installerFileName: String
    public let method: Method
    /// Where the client ends up, as Windows paths, checked in order.
    public let clientPaths: [String]

    /// URL checked with HEAD on 2026-09-14 (200, 2 380 800 B). `/S` is the silent
    /// flag Lutris passes to this installer. The install path matches the
    /// LauncherPath recorded in a real Steam appmanifest.
    public static let steam = StoreClient(
        id: "steam", displayName: "Steam",
        installerURL: URL(string: "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe")!,
        installerFileName: "SteamSetup.exe",
        method: .exe(arguments: ["/S"]),
        clientPaths: [#"C:\Program Files (x86)\Steam\steam.exe"#])

    /// URL checked on 2026-09-14 (303 to EpicInstaller-20.1.4.msi, 87 310 336 B).
    /// `msiexec /i … /qn` installed it silently under Wine Staging 11.17 on
    /// 2026-09-14, exit 0, client at the first path below -- the same path
    /// CrossOver used. The x86 variant is still checked.
    public static let epic = StoreClient(
        id: "epic", displayName: "Epic Games Launcher",
        installerURL: URL(string: "https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncherInstaller.msi")!,
        installerFileName: "EpicGamesLauncherInstaller.msi",
        method: .msi(arguments: ["/qn"]),
        clientPaths: [#"C:\Program Files\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe"#,
                      #"C:\Program Files (x86)\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe"#])

    /// URL checked on 2026-09-28: 200, 259 083 384 B, and its first two bytes
    /// are `MZ`, so it is the installer itself and not a landing page. The
    /// installer is NSIS, whose silent switch is `/S`. The paths below are the
    /// ones this launcher has used since it stopped being called Uplay;
    /// `install` refuses unless the client turns up at one of them, so a wrong
    /// guess fails loudly instead of leaving a bottle that looks set up.
    ///
    /// Games installed through it do not appear under My Games yet: Amphora
    /// reads Steam's and Epic's own manifests, and has nothing to read for this
    /// one.
    public static let ubisoft = StoreClient(
        id: "ubisoft", displayName: "Ubisoft Connect",
        installerURL: URL(string: "https://ubistatic3-a.akamaihd.net/orbit/launcher_installer/UbisoftConnectInstaller.exe")!,
        installerFileName: "UbisoftConnectInstaller.exe",
        method: .exe(arguments: ["/S"]),
        clientPaths: [#"C:\Program Files (x86)\Ubisoft\Ubisoft Game Launcher\UbisoftConnect.exe"#,
                      #"C:\Program Files (x86)\Ubisoft\Ubisoft Game Launcher\Uplay.exe"#,
                      #"C:\Program Files\Ubisoft\Ubisoft Game Launcher\UbisoftConnect.exe"#])

    public static let all = [steam, epic, ubisoft]

    public static func named(_ id: String) -> StoreClient? {
        all.first { $0.id == id.lowercased() }
    }
}

public enum StoreInstaller {
    public struct StoreError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// When `install` put this client in this bottle, from the receipt it left
    /// behind. A client installed before Amphora kept receipts, or by hand, has
    /// none; the caller decides what to do about that.
    public static func installedAt(_ store: StoreClient, in bottle: Bottle) -> Date? {
        let file = bottle.url.appendingPathComponent("amphora-stores.json")
        guard let data = try? Data(contentsOf: file),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entry = entries[store.id] as? [String: Any],
              let stamp = entry["installedAt"] as? String else { return nil }
        return ISO8601DateFormatter().date(from: stamp)
    }

    /// Windows path of the installed client, if any.
    public static func installedClient(_ store: StoreClient, in bottle: Bottle) -> String? {
        store.clientPaths.first { path in
            WindowsPath.hostURL(for: path, prefix: bottle.url).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    public static func engine(for bottle: Bottle, root: URL = AmphoraPaths.engines) throws -> (receipt: EngineReceipt, directory: URL) {
        guard bottle.kind == .amphora else {
            throw StoreError("\"\(bottle.name)\" is a CrossOver bottle; stores are installed into Amphora bottles only")
        }
        guard let engine = EngineReceipt.installed(root: root).first(where: { $0.receipt.id == bottle.engineID }) else {
            throw StoreError("bottle \"\(bottle.name)\" was created with \(bottle.engineID ?? "an unknown engine"), which is no longer installed")
        }
        return engine
    }

    /// Makes executables in an Amphora bottle use the engine's DXVK: places the
    /// DLLs if they are not there yet and writes per-app overrides. For a game
    /// whose exe Wine would otherwise run on wined3d, which cannot create a D3D11
    /// device on current macOS (seen with the Epic launcher on Wine 11).
    public static func applyDXVK(executables: [String], in bottle: Bottle,
                                 log: @escaping @Sendable (String) -> Void) throws {
        try Rosetta.require()
        let engine = try engine(for: bottle)
        guard let payload = GraphicsLayers.dxvkPayload(engineDirectory: engine.directory) else {
            throw StoreError("\(engine.receipt.id) carries no DXVK payload; create the bottle with whiskywine")
        }
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        let env = BottleManager.environment(prefix: bottle.url)
        try GraphicsLayers.deployDXVK(payload: payload, prefix: bottle.url, profile: .game(executables: executables), regAdd: { key, name, data in
            guard let r = Shell.run(wine.path, ["reg", "add", key, "/v", name, "/t", "REG_SZ", "/d", data, "/f"],
                                    environment: env, timeout: 60), r.status == 0 else {
                throw GraphicsLayers.LayerError("could not write \(key)\\\(name)")
            }
        }, log: log)
    }

    public static func install(_ store: StoreClient, into bottle: Bottle, downloads: URL = AmphoraPaths.downloads,
                               dryRun: Bool = false, log: @escaping @Sendable (String) -> Void) throws {
        let engine = try engine(for: bottle)
        if let existing = installedClient(store, in: bottle) {
            throw StoreError("\(store.displayName) is already installed in \"\(bottle.name)\" at \(existing)")
        }
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        let wineserver = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
        let installer = downloads.appendingPathComponent(store.installerFileName)
        let arguments: [String]
        switch store.method {
        case .exe(let extra): arguments = [installer.path] + extra
        case .msi(let extra): arguments = ["msiexec", "/i", installer.path] + extra
        }

        log("store    \(store.displayName) → bottle \"\(bottle.name)\" (\(engine.receipt.id))")
        log("download \(store.installerURL.absoluteString)")
        let shown = arguments.map { ReportRenderer.tilde($0) }.map { $0.contains(" ") ? "'\($0)'" : $0 }
        log("run      WINEPREFIX=… \(ReportRenderer.tilde(wine.path)) \(shown.joined(separator: " "))")
        log("expect   \(store.clientPaths.joined(separator: " or "))")
        if dryRun { return }
        try Rosetta.require()

        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try EngineInstaller.download(store.installerURL, to: installer, expectedSize: 0, log: log)
        // Vendor installers change under the same URL, so there is nothing to pin
        // against; the digest is recorded so a failed install can be traced.
        let digest = try EngineInstaller.sha256(of: installer)
        log("         installer sha256 \(digest)")

        // Installers put shortcuts on the desktop; keep that desktop the bottle's own.
        try HomeIsolation.isolate(prefix: bottle.url, log: log)
        let env = BottleManager.environment(prefix: bottle.url)
        log("         running the installer (this can take a few minutes)")
        guard let result = Shell.run(wine.path, arguments, environment: env, timeout: 1800) else {
            throw StoreError("\(store.installerFileName) did not finish within 30 minutes")
        }
        _ = Shell.run(wineserver.path, ["-w"], environment: env, timeout: 300)

        guard let client = installedClient(store, in: bottle) else {
            let tail = result.output.split(separator: "\n").suffix(6).joined(separator: " | ")
            throw StoreError("the installer exited with status \(result.status) but \(store.displayName) was not found at \(store.clientPaths.joined(separator: " or "))\(tail.isEmpty ? "" : ": \(tail)")")
        }
        try record(store: store, bottle: bottle, installerSHA256: digest)
        log("         installed at \(client) (installer exit status \(result.status))")
    }

    /// Starts the client and returns at once; its output goes to a log file in
    /// the bottle. Signing in happens in the client's own window.
    @discardableResult
    public static func open(_ store: StoreClient, in bottle: Bottle, arguments: [String] = [],
                            environment extra: [String: String] = [:], launcherFixes: Bool = true,
                            prepareOnly: Bool = false,
                            log: @escaping @Sendable (String) -> Void) throws -> URL {
        try Rosetta.require()
        let engine = try engine(for: bottle)
        guard let client = installedClient(store, in: bottle) else {
            throw StoreError("\(store.displayName) is not installed in \"\(bottle.name)\"; run `amphora stores install \(store.id) --bottle \"\(bottle.name)\"`")
        }
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        try HomeIsolation.isolate(prefix: bottle.url, log: log)
        // The store installs Microsoft's runtime for its games; see VCRuntime
        // for why that alone does not reach them. Bottles made before Amphora
        // did this at creation get it here.
        try VCRuntime.preferInstalled(prefix: bottle.url, wine: wine,
                                      environment: BottleManager.environment(prefix: bottle.url), log: log)

        var extra = extra
        if launcherFixes, let profile = LauncherProfile.forStore(store.id) {
            if let payload = GraphicsLayers.dxvkPayload(engineDirectory: engine.directory) {
                let regEnv = BottleManager.environment(prefix: bottle.url)
                try GraphicsLayers.deployDXVK(payload: payload, prefix: bottle.url, profile: profile, regAdd: { key, name, data in
                    guard let r = Shell.run(wine.path, ["reg", "add", key, "/v", name, "/t", "REG_SZ", "/d", data, "/f"],
                                            environment: regEnv, timeout: 60), r.status == 0 else {
                        throw GraphicsLayers.LayerError("could not write \(key)\\\(name)")
                    }
                }, log: log)
                // No `wineserver -w` here: it waits for every process in the prefix,
                // so with the client already running it stalled for two minutes.
                // reg add writes through the live wineserver, which new processes see.
            } else {
                log("note     \(engine.receipt.id) carries no DXVK; launcher windows are likely to stay black (install whiskywine)")
            }
            if store.id == StoreClient.epic.id {
                // The launcher signs in through Epic Online Services, whose installer
                // needs .NET; see EpicOnlineServices and WineMono.
                if try WineMono.ensureInstalled(prefix: bottle.url, wine: wine, log: log) {
                    try EpicOnlineServices.ensureInstalled(prefix: bottle.url, wine: wine, log: log)
                } else {
                    log("note     \(engine.receipt.id) ships no Wine Mono its Wine accepts, so Epic Online Services cannot be installed")
                }
            }
            if store.id == StoreClient.epic.id { try prepareInstallFolder(in: bottle, log: log) }
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let fixes = LauncherProfile.macOSFixes(version: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
                .merging(profile.environment) { $1 }
            extra = fixes.merging(extra) { $1 }
        }
        if prepareOnly {
            log("env      " + extra.keys.sorted().joined(separator: " "))
            log("prepared \(store.displayName) in \"\(bottle.name)\"; not started (--prepare-only)")
            return bottle.url
        }
        let logs = bottle.url.appendingPathComponent("amphora-logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let logFile = logs.appendingPathComponent("\(store.id)-\(stamp).log")

        let process = Process()
        process.executableURL = wine
        process.arguments = [client] + arguments
        process.environment = BottleManager.environment(prefix: bottle.url, extra: extra)
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logFile)
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        if !extra.isEmpty {
            log("env      " + extra.keys.sorted().map { "\($0)=\(ReportRenderer.tilde(extra[$0]!))" }.joined(separator: " "))
        }
        log("opened   \(store.displayName) in \"\(bottle.name)\" (pid \(process.processIdentifier))\(arguments.isEmpty ? "" : " with \(arguments.joined(separator: " "))"); Wine output → \(ReportRenderer.tilde(logFile.path))")
        return logFile
    }

    /// The folder the Epic launcher can be pointed at instead of Program Files.
    ///
    /// Asked to install a game under `C:\\Program Files`, the launcher runs its
    /// `prepareinstalldir` commandlet, decides it has not gained write access
    /// and stops with alert DP-07 -- twice on this machine, in two bottles on
    /// two engines, both times for RedDeadRedemption2, before anything was
    /// downloaded. The folder is writable: `cmd` creates a file in it. It is the
    /// permission check, which Wine has no real answer for, that fails. Epic's
    /// own page for that code lists picking another install folder as the fix,
    /// so one is kept ready off the root. Choosing it is still the user's to do,
    /// in the launcher's own dialog: nothing here can set it for them.
    static func prepareInstallFolder(in bottle: Bottle, log: @Sendable (String) -> Void) throws {
        let games = bottle.url.appendingPathComponent("drive_c/Games")
        guard !FileManager.default.fileExists(atPath: games.path) else { return }
        try FileManager.default.createDirectory(at: games, withIntermediateDirectories: true)
        log(#"note     made C:\Games. Install games there rather than under C:\Program Files, which the launcher refuses with DP-07."#)
    }

    private static func record(store: StoreClient, bottle: Bottle, installerSHA256: String) throws {
        let file = bottle.url.appendingPathComponent("amphora-stores.json")
        var entries = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
        entries[store.id] = [
            "installedAt": ISO8601DateFormatter().string(from: Date()),
            "installerURL": store.installerURL.absoluteString,
            "installerSHA256": installerSHA256,
        ]
        let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: file)
    }
}

extension StoreInstaller {
    /// Programs in a game's folder that are not the game: crash reporters and
    /// the redistributable installers stores ship beside it. Pointing these at
    /// DXVK would do nothing and would fill the registry with noise.
    static let notTheGame = ["unitycrashhandler", "crashreportclient", "crashhandler",
                             "vcredist", "dxsetup", "dotnetfx", "oalinst", "setup",
                             "uninstall", "directx", "epicwebhelper"]

    /// The game's own executables, nearest the top first. Unity puts one at the
    /// root, Unreal keeps it under Binaries/Win64, so a few levels are searched
    /// and the list is capped: a registry group per executable is cheap, a
    /// hundred of them is not.
    public static func gameExecutables(in game: InstalledGame, limit: Int = 8) -> [String] {
        guard let root = game.installURL else { return [] }
        let fm = FileManager.default
        var found: [(depth: Int, name: String)] = []
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let url as URL in walker {
            guard url.pathExtension.lowercased() == "exe" else { continue }
            let depth = url.pathComponents.count - root.pathComponents.count
            if depth > 4 { continue }
            let name = url.lastPathComponent
            let lowered = name.lowercased()
            if notTheGame.contains(where: { lowered.contains($0) }) { continue }
            found.append((depth, name))
        }
        return Array(found.sorted { $0.depth < $1.depth }.map(\.name).prefix(limit))
    }

    /// Makes a game draw through DXVK, unless something already decided how it
    /// should draw.
    ///
    /// Wine's own Direct3D 11 cannot create a device on current macOS -- the
    /// game says so in its own words, "Failed to initialize graphics", and
    /// stops before its first frame. A game with a recipe has its graphics
    /// chosen there; a game without one has nobody to choose, so Amphora does
    /// what it knows works on this stack.
    ///
    /// Returns the executables it set up, empty when there was nothing to do.
    @discardableResult
    public static func prepareGraphics(for game: InstalledGame, in bottle: Bottle,
                                       log: @escaping @Sendable (String) -> Void) throws -> [String] {
        let executables = gameExecutables(in: game)
        guard let first = executables.first else { return [] }
        let registry = (try? String(contentsOf: bottle.url.appendingPathComponent("user.reg"), encoding: .utf8))
            .map(WineRegistry.parse) ?? [:]
        let key = #"Software\Wine\AppDefaults\"# + first + #"\DllOverrides"#
        if WineRegistry.find(key, in: registry)?.isEmpty == false { return [] }
        try applyDXVK(executables: executables, in: bottle, log: log)
        return executables
    }
}
