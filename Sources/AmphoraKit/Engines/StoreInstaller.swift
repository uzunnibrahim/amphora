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

    public static let all = [steam, epic]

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
            if store.id == StoreClient.epic.id {
                try prepareInstallFolder(in: bottle, log: log)
                try allowInstallsInto(bottle, log: log)
            }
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
        if store.id == StoreClient.epic.id {
            // Under `umask 0` every folder the launcher and its install helper
            // create is world-writable, which is the only form of "you may write
            // here" Wine can hand back to the launcher's own check. See
            // `allowInstallsInto`.
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", #"umask 0; exec "$@""#, "sh", wine.path, client] + arguments
        } else {
            process.executableURL = wine
            process.arguments = [client] + arguments
        }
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

    /// Permissions for a folder a game can be installed into.
    ///
    /// Measured on 2026-09-17 with Wine's own call trace. Asked to install, the
    /// launcher reads the destination's ACL, and when it does not find write
    /// access there it runs its `prepareinstalldir` helper, which calls
    /// `SetNamedSecurityInfoW` to add an entry for itself. Wine has nowhere to
    /// put that entry: it turns a file's ACL back into Unix permission bits, so
    /// the launcher reads the folder again, still finds no grant, and stops with
    /// DP-07 -- "Authorize success without gaining access" in its own log.
    ///
    /// What Wine does map is the "others" bits onto the Everyone entry. A
    /// destination at 0775 was refused; the same folder at 0777 was accepted and
    /// the launcher went straight on to downloading. So Amphora makes the
    /// folders a game can land in world-writable, and starts the launcher under
    /// `umask 0` so the ones it creates itself come out the same way.
    ///
    /// Nothing leaves the bottle: `~/Library` is 0700, so no other account on
    /// this Mac can reach any of it whatever the bits say.
    static let installFolderMode: NSNumber = 0o777

    /// Roots a game can be installed into, as host paths.
    static func installRoots(in bottle: Bottle) -> [URL] {
        ["Games", "Program Files/Epic Games", "Program Files (x86)/Epic Games"]
            .map { bottle.url.appendingPathComponent("drive_c/\($0)") }
    }

    /// Makes those roots, and each game folder already in them, writable the way
    /// the launcher's check wants. The launcher's own program folder is left
    /// alone: it is not an install destination.
    static func allowInstallsInto(_ bottle: Bottle, log: @Sendable (String) -> Void) throws {
        let fm = FileManager.default
        var touched = 0
        for root in installRoots(in: bottle) {
            guard fm.fileExists(atPath: root.path) || root.lastPathComponent == "Games" else { continue }
            if !fm.fileExists(atPath: root.path) {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
            }
            try fm.setAttributes([.posixPermissions: installFolderMode], ofItemAtPath: root.path)
            touched += 1
            let children = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            for child in children where child != "Launcher" {
                var isDirectory: ObjCBool = false
                let path = root.appendingPathComponent(child).path
                guard fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                try? fm.setAttributes([.posixPermissions: installFolderMode], ofItemAtPath: path)
                touched += 1
            }
        }
        if touched > 0 {
            log("folders  \(touched) install folder(s) made writable the way the launcher's check reads them")
        }
    }

    /// Makes the folder the launcher's install dialog is pointing at, before the
    /// user presses Install.
    ///
    /// The check only passes for a folder that already exists with write for
    /// everyone; a folder that is not there sends the launcher down the helper
    /// path that cannot succeed under Wine. The launcher names the folder in its
    /// own log the moment the dialog opens -- `FINAL DestinationPath=` -- which
    /// is the one moment Amphora can act on it and still be early.
    ///
    /// Returns the folders it had to make or change.
    ///
    /// Every destination the log names is prepared, not only the newest: a game
    /// whose dialog was opened before Amphora knew about any of this is exactly
    /// the one that will be tried again.
    @discardableResult
    public static func allowPendingInstalls(in bottle: Bottle) -> [URL] {
        guard let log = LauncherDiagnosis.newestLauncherLog(bottle),
              let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        let marker = "FINAL DestinationPath='"
        let fm = FileManager.default
        var prepared: [URL] = []
        var seen: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) where line.contains(marker) {
            guard let start = line.range(of: marker),
                  let end = line.range(of: "'", range: start.upperBound..<line.endIndex) else { continue }
            // The launcher writes Windows paths with forward slashes.
            let windows = String(line[start.upperBound..<end.lowerBound]).replacingOccurrences(of: "/", with: #"\"#)
            guard !windows.isEmpty, seen.insert(windows).inserted,
                  let host = WindowsPath.hostURL(for: windows, prefix: bottle.url) else { continue }
            let mode = (try? fm.attributesOfItem(atPath: host.path)[.posixPermissions]) as? NSNumber
            if mode == installFolderMode { continue }
            do {
                if !fm.fileExists(atPath: host.path) {
                    try fm.createDirectory(at: host, withIntermediateDirectories: true)
                }
                try fm.setAttributes([.posixPermissions: installFolderMode], ofItemAtPath: host.path)
                prepared.append(host)
            } catch {
                continue
            }
        }
        return prepared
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
        log(#"note     made C:\Games, for a game you would rather not keep under Program Files."#)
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
