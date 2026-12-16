import Foundation

/// Written into the root of every bottle Amphora creates.
public struct AmphoraBottleConfig: Codable, Sendable, Equatable {
    public let name: String
    public let engineID: String
    public let backend: String
    public let engineVersion: String
    public let createdAt: String
    /// Variables every program in this bottle runs with, the way CrossOver's
    /// cxbottle.conf carries `[EnvironmentVariables]`. A recipe's `prefix.env`
    /// lands here; bottles made before this existed simply have none.
    public var environment: [String: String]?

    public static let fileName = "amphora-bottle.json"

    public static func load(from prefix: URL) -> AmphoraBottleConfig? {
        guard let data = try? Data(contentsOf: prefix.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(AmphoraBottleConfig.self, from: data)
    }

    public func write(to prefix: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: prefix.appendingPathComponent(Self.fileName))
    }
}

/// Creates Wine prefixes ("bottles") with an engine Amphora installed.
public enum BottleManager {
    public struct BottleError: Error, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// Environment for running an engine against a prefix: the bottle's own
    /// variables first, then whatever the caller adds. Which prefix it is comes
    /// last and from nowhere else: a variable kept in a bottle must not be able
    /// to point Wine at a different one.
    public static func environment(prefix: URL, extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["WINEDEBUG"] = env["WINEDEBUG"] ?? "-all"
        if let bottle = AmphoraBottleConfig.load(from: prefix)?.environment {
            env.merge(bottle) { $1 }
        }
        env.merge(extra) { $1 }
        env["WINEPREFIX"] = prefix.path
        return env
    }

    public static func validate(name: String) throws {
        let pattern = try! NSRegularExpression(pattern: #"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$"#)
        guard pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else {
            throw BottleError("bottle names use letters, digits, spaces, '.', '_' and '-' (up to 64 characters), starting with a letter or digit")
        }
    }

    @discardableResult
    public static func create(name: String, engine: (receipt: EngineReceipt, directory: URL),
                              root: URL = AmphoraPaths.bottles, dryRun: Bool = false,
                              log: @escaping @Sendable (String) -> Void) throws -> URL? {
        try validate(name: name)
        let fm = FileManager.default
        let prefix = root.appendingPathComponent(name)
        // Written before wineboot and removed when the bottle is finished, so a
        // creation that was cut short -- the app was quit, the Mac lost power --
        // can be told apart from a bottle and from somebody else's folder.
        let marker = root.appendingPathComponent(".creating-\(name)")
        if fm.fileExists(atPath: prefix.path) {
            guard !dryRun, AmphoraBottleConfig.load(from: prefix) == nil, abandoned(marker) else {
                throw BottleError("a bottle named \"\(name)\" already exists at \(ReportRenderer.tilde(prefix.path))")
            }
            log("note     removing what an unfinished attempt left at \(ReportRenderer.tilde(prefix.path))")
            try fm.removeItem(at: prefix)
        }
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        let wineserver = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
        guard fm.isExecutableFile(atPath: wine.path) else {
            throw BottleError("\(engine.receipt.id) has no wine binary at \(ReportRenderer.tilde(wine.path))")
        }

        // Empty overrides for mscoree and mshtml stop wineboot from offering to
        // install Wine Mono and Gecko, a dialog that hangs unattended setups.
        // Wine Mono comes afterwards from the engine's own copy, with no dialog.
        let env = environment(prefix: prefix, extra: ["WINEDLLOVERRIDES": "mscoree,mshtml="])
        let monoRuntime = WineMono.bundledRuntime(wineBinary: wine)
        log("bottle   \(name)")
        log("engine   \(engine.receipt.id)")
        log("prefix   \(ReportRenderer.tilde(prefix.path))")
        log("run      WINEPREFIX=… WINEDLLOVERRIDES='mscoree,mshtml=' \(ReportRenderer.tilde(wine.path)) wineboot --init")
        log("run      \(ReportRenderer.tilde(wineserver.path)) -w")
        log("then     keep Desktop, Documents and the other user folders inside the bottle")
        if let monoRuntime {
            log("run      WINEPREFIX=… \(ReportRenderer.tilde(wine.path)) regsvr32 /s mscoree.dll (Wine Mono from the engine's \(monoRuntime.lastPathComponent))")
        }
        if dryRun { return nil }
        try Rosetta.require()

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: marker)
        // The prefix did not exist when this started, so everything in it is
        // this call's own. A bottle that failed half-way would be listed
        // nowhere and would still block the next attempt under the same name.
        var finished = false
        defer {
            if !finished {
                _ = Shell.run(wineserver.path, ["-k"], environment: env, timeout: 30)
                try? fm.removeItem(at: prefix)
            }
            try? fm.removeItem(at: marker)
        }
        guard let boot = Shell.run(wine.path, ["wineboot", "--init"], environment: env, timeout: 600) else {
            throw BottleError("wineboot did not finish within 10 minutes")
        }
        guard boot.status == 0 else {
            let tail = boot.output.split(separator: "\n").suffix(5).joined(separator: " | ")
            throw BottleError("wineboot exited with status \(boot.status)\(tail.isEmpty ? "" : ": \(tail)")")
        }
        _ = Shell.run(wineserver.path, ["-w"], environment: env, timeout: 300)

        for required in ["drive_c", "system.reg", "user.reg", "dosdevices"] {
            guard fm.fileExists(atPath: prefix.appendingPathComponent(required).path) else {
                throw BottleError("wineboot finished but \(required) is missing in \(ReportRenderer.tilde(prefix.path))")
            }
        }

        // wineboot has just linked the user folders to the Mac's; see HomeIsolation.
        try HomeIsolation.isolate(prefix: prefix, log: log)
        // Reported, not fatal: opening a store or running a program tries again.
        do {
            try VCRuntime.preferInstalled(prefix: prefix, wine: wine,
                                          environment: environment(prefix: prefix), log: log)
        } catch {
            log("note     \(error)")
        }
        if monoRuntime != nil {
            // Most of a bottle works without .NET, so this is reported, not fatal;
            // opening the Epic launcher tries again.
            do {
                try WineMono.ensureInstalled(prefix: prefix, wine: wine, log: log)
            } catch {
                log("note     \(error)")
            }
        }

        let config = AmphoraBottleConfig(name: name, engineID: engine.receipt.id, backend: engine.receipt.backend,
                                         engineVersion: engine.receipt.version,
                                         createdAt: ISO8601DateFormatter().string(from: Date()))
        try config.write(to: prefix)
        finished = true
        log("         created")
        return prefix
    }

    /// True when `marker` was left by a creation that is no longer running.
    static func abandoned(_ marker: URL) -> Bool {
        guard let text = try? String(contentsOf: marker, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        // Signal 0 delivers nothing; it only says whether the process is there.
        return kill(pid, 0) != 0 && errno == ESRCH
    }
}

/// What deleting a bottle would take with it, read before anything is removed.
/// A bottle is a Wine prefix plus whatever was installed into it, so the only
/// honest way to ask for confirmation is to name what is inside.
public struct BottleContents: Sendable {
    public let bottle: Bottle
    public let games: [InstalledGame]
    /// Store clients installed in the bottle, by display name.
    public let clients: [String]
    /// What the files add up to. Game folders cloned from another bottle share
    /// their storage on APFS, so this is what the bottle holds, not what
    /// deleting it hands back.
    public let sizeBytes: Int64

    public var isEmpty: Bool { games.isEmpty && clients.isEmpty }
}

extension BottleManager {
    public static func contents(of bottle: Bottle) -> BottleContents {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if let walker = FileManager.default.enumerator(at: bottle.url, includingPropertiesForKeys: keys,
                                                       options: [.skipsHiddenFiles]) {
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
            }
        }
        let clients = StoreClient.all
            .filter { StoreInstaller.installedClient($0, in: bottle) != nil }
            .map(\.displayName)
        return BottleContents(bottle: bottle, games: bottle.games, clients: clients, sizeBytes: total)
    }

    /// Deletes an Amphora bottle. CrossOver bottles are never touched, and a
    /// bottle holding a game or a store client needs `confirmed`, because the
    /// game files live inside the bottle and go with it.
    public static func remove(_ bottle: Bottle, confirmed: Bool = false, dryRun: Bool = false,
                              log: @Sendable (String) -> Void) throws {
        guard bottle.kind == .amphora else {
            throw BottleError("\"\(bottle.name)\" is a CrossOver bottle; Amphora does not delete those")
        }
        let held = contents(of: bottle)
        log("bottle   \(bottle.name) (\(bottle.engineID ?? "engine unknown"))")
        log("path     \(ReportRenderer.tilde(bottle.url.path))")
        log("holds    \(DoctorReport.gib(held.sizeBytes))")
        if !held.clients.isEmpty { log("clients  \(held.clients.joined(separator: ", "))") }
        for game in held.games {
            log("game     \(game.name)\(game.sizeBytes.map { " (\(DoctorReport.gib($0)))" } ?? "")")
        }
        // A dry run answers rather than fails: saying "this one would need
        // --yes" is the point of asking.
        if dryRun {
            log(held.isEmpty ? "dry run  nothing was deleted"
                             : "dry run  nothing was deleted; deleting this one needs --yes")
            return
        }
        if !held.isEmpty, !confirmed {
            throw BottleError("\"\(bottle.name)\" holds \(held.games.count) game(s) and \(held.clients.count) store client(s); pass --yes to delete it anyway")
        }
        try FileManager.default.removeItem(at: bottle.url)
        log("deleted  \(bottle.name)")
    }
}
