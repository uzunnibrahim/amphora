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
    /// variables first, then whatever the caller adds.
    public static func environment(prefix: URL, extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path
        env["WINEDEBUG"] = env["WINEDEBUG"] ?? "-all"
        if let bottle = AmphoraBottleConfig.load(from: prefix)?.environment {
            env.merge(bottle) { $1 }
        }
        env.merge(extra) { $1 }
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
        if fm.fileExists(atPath: prefix.path) {
            throw BottleError("a bottle named \"\(name)\" already exists at \(ReportRenderer.tilde(prefix.path))")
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
        log("         created")
        return prefix
    }
}
