import Foundation

/// What `amphora apply` will change in a bottle for one recipe, worked out
/// completely before anything runs so `--dry-run` shows the real thing.
public struct ApplyPlan: Sendable {
    public struct Artifact: Sendable, Equatable {
        public let id: String
        public let url: URL
        public let sha256: String
        /// Path inside the downloaded archive, when it is one.
        public let archiveMember: String?
        /// Windows path inside the prefix.
        public let installTo: String
        /// File name beside the destination, e.g. `amd_ags_orig.dll`.
        public let backupOriginalAs: String?
    }

    public struct GameFileEdit: Sendable, Equatable {
        /// Windows path inside the prefix.
        public let path: String
        public let pointer: String
        public let from: String
        public let to: String
        /// Windows path, or nil when the recipe names no backup.
        public let backupAs: String?
        public let why: String
    }

    public enum Action: Sendable, Equatable {
        case registry(key: String, name: String, value: String, type: String)
        case dllOverrides(key: String, values: [String: String])
        /// What Windows version the prefix reports, as winecfg would set it.
        case windowsVersion(WindowsVersion)
        /// Variables kept in the bottle, so every later run has them.
        case environment([String: String])
        /// The engine's own DXVK, which a `dxvk` recipe needs in the prefix:
        /// outside CrossOver there is no CX_GRAPHICS_BACKEND to switch.
        case placeDXVK
        case artifact(Artifact)
        case gameFile(GameFileEdit)
        case skipped(what: String, reason: String)

        /// One line for the record kept in the bottle; nil for what did not run.
        var summary: String? {
            switch self {
            case .registry(let key, let name, let value, _): return "registry \(key)\\\(name)=\(value)"
            case .dllOverrides(let key, let values): return "overrides \(key): \(values.keys.sorted().joined(separator: ", "))"
            case .windowsVersion(let version): return "windows version \(version.id)"
            case .environment(let values): return "environment \(values.keys.sorted().joined(separator: ", "))"
            case .placeDXVK: return "dxvk placed"
            case .artifact(let a): return "artifact \(a.id) → \(a.installTo)"
            case .gameFile(let e): return "config \(e.path) \(e.pointer) = \(e.to)"
            case .skipped: return nil
            }
        }
    }

    public let recipeID: String
    public let bottleName: String
    public let engineID: String
    public let actions: [Action]
    /// Worth saying, not worth stopping for.
    public let notes: [String]

    public var changes: [Action] {
        actions.filter { action in
            if case .skipped = action { return false }
            return true
        }
    }
}

/// Applies a recipe to an Amphora bottle: registry entries, DLL overrides, the
/// graphics stack, downloaded artifacts and the game's own config.
///
/// The plan is built first and completely, so a dry run prints exactly what a
/// real run would do, and so a recipe that cannot be honoured here fails before
/// anything is written.
public enum RecipeApplier {
    public struct ApplyError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Plan

    public static func plan(recipe doc: JSONValue, bottle: Bottle,
                            engine: (receipt: EngineReceipt, directory: URL),
                            game: InstalledGame?, system: SystemInfo) throws -> ApplyPlan {
        let id = doc["id"]?.string ?? "?"
        let requires = doc["requires"]
        var actions: [ApplyPlan.Action] = []
        var notes: [String] = []

        guard bottle.kind == .amphora else {
            throw ApplyError("\"\(bottle.name)\" is a CrossOver bottle; apply writes to Amphora's own bottles only")
        }
        let backend = requires?["engine"]?["backend"]?.string ?? "?"
        guard backend == engine.receipt.backend else {
            throw ApplyError("the recipe needs the \(backend) backend and bottle \"\(bottle.name)\" runs \(engine.receipt.backend)")
        }
        for (key, wrongOrder, word) in [("min_version", ComparisonResult.orderedAscending, "at least"),
                                        ("max_version", .orderedDescending, "at most")] {
            guard let bound = requires?["engine"]?[key]?.string, bound != "UNVERIFIED" else { continue }
            if Version.compare(engine.receipt.version, bound) == wrongOrder {
                throw ApplyError("\(engine.receipt.id) is outside the recipe's range: it needs \(word) \(bound)")
            }
        }
        if let min = requires?["macos"]?["min"]?.string, min != "UNVERIFIED",
           Version.compare(system.macOSVersion, min) == .orderedAscending {
            throw ApplyError("the recipe needs macOS \(min) and this Mac runs \(system.macOSVersion)")
        }

        let stackValue = requires?["graphics"]?["stack"]
        let stacks = stackValue?.array?.compactMap(\.string) ?? [stackValue?.string].compactMap { $0 }
        var chosenStack: String?
        if stacks.contains("dxvk"), GraphicsLayers.dxvkPayload(engineDirectory: engine.directory) != nil {
            chosenStack = "dxvk"
            actions.append(.placeDXVK)
        } else if stacks.contains("wined3d") {
            chosenStack = "wined3d"
            notes.append("the recipe runs on wined3d, the engine's own renderer, so there is nothing to place")
        } else if stacks.isEmpty {
            notes.append("the recipe names no graphics stack")
        } else {
            throw ApplyError("\(engine.receipt.id) carries none of the recipe's graphics stacks (\(stacks.joined(separator: ", ")))")
        }

        // Only the variables that mean something inside a prefix. $PREFIX and
        // $TEMP have no Windows spelling, so a recipe using them fails loudly
        // rather than writing to a folder literally called $PREFIX.
        let userFolder = ((try? FileManager.default.contentsOfDirectory(atPath: bottle.url.appendingPathComponent("drive_c/users").path)) ?? [])
            .sorted().first { $0 != "Public" }
        let variables: [String: String] = [
            "PROGRAM_FILES": #"C:\Program Files"#,
            "PROGRAM_FILES_X86": #"C:\Program Files (x86)"#,
            "PROGRAM_DATA": #"C:\ProgramData"#,
            "DRIVE_C": "C:",
            "GAME_DIR": game?.installWindowsPath ?? "",
            "BOTTLE": bottle.name,
            "APP_DATA": userFolder.map { #"C:\users\"# + $0 + #"\AppData\Roaming"# } ?? "",
        ]
        func resolved(_ raw: String, field: String) throws -> String {
            do {
                return try LaunchPlan.resolve(raw, variables: variables, field: field)
            } catch {
                throw ApplyError("\(error)")
            }
        }
        // A path in a recipe uses forward slashes; an environment value is not
        // necessarily a path, so only paths are converted.
        func windowsPath(_ raw: String, field: String) throws -> String {
            try resolved(raw, field: field).replacingOccurrences(of: "/", with: #"\"#)
        }

        let context = Condition.Context(engineVersion: engine.receipt.version, engineBackend: backend,
                                        graphicsStack: chosenStack, macosVersion: system.macOSVersion,
                                        chip: system.chip)
        func passes(_ node: JSONValue, _ what: String) -> Bool {
            guard let text = node["condition"]?.string else { return true }
            guard let condition = try? Condition(text) else {
                actions.append(.skipped(what: what, reason: "condition `\(text)` does not parse"))
                return false
            }
            switch condition.evaluate(in: context) {
            case .some(true):
                return true
            case .some(false):
                actions.append(.skipped(what: what, reason: "condition `\(text)` is false here"))
                return false
            case .none:
                actions.append(.skipped(what: what, reason: "condition `\(text)` cannot be evaluated here"))
                return false
            }
        }

        for (i, entry) in (doc["prefix"]?["registry"]?.array ?? []).enumerated() {
            guard let key = entry["key"]?.string, let name = entry["name"]?.string, let type = entry["type"]?.string else {
                throw ApplyError("prefix.registry[\(i)] is missing key, name or type")
            }
            guard passes(entry, "registry \(key)\\\(name)") else { continue }
            let value = entry["value"]?.string ?? entry["value"]?.number.map { String(Int($0)) } ?? ""
            actions.append(.registry(key: key, name: name, value: value, type: type))
        }

        for (i, group) in (doc["prefix"]?["dll_overrides"]?.array ?? []).enumerated() {
            let scope = group["scope"]?.string ?? "prefix"
            guard passes(group, "DLL overrides for \(scope)") else { continue }
            guard case .object(let raw)? = group["overrides"], !raw.isEmpty else {
                throw ApplyError("prefix.dll_overrides[\(i)].overrides is empty or not a mapping")
            }
            let key = scope == "prefix"
                ? #"HKCU\Software\Wine\DllOverrides"#
                : #"HKCU\Software\Wine\AppDefaults\"# + scope.dropFirst("app:".count) + #"\DllOverrides"#
            actions.append(.dllOverrides(key: key, values: raw.mapValues { $0.string ?? "" }))
        }

        for (i, art) in (doc["artifacts"]?.array ?? []).enumerated() {
            let artifactID = art["id"]?.string ?? "#\(i)"
            guard passes(art, "artifact \(artifactID)") else { continue }
            guard let link = art["url"]?.string, let url = URL(string: link),
                  let sha = art["sha256"]?.string, let installTo = art["install_to"]?.string else {
                throw ApplyError("artifacts[\(i)] is missing url, sha256 or install_to")
            }
            actions.append(.artifact(.init(
                id: artifactID, url: url, sha256: sha,
                archiveMember: art["archive_member"]?.string,
                installTo: try windowsPath(installTo, field: "artifacts[\(i)].install_to"),
                backupOriginalAs: art["backup_original_as"]?.string)))
        }

        for (i, edit) in (doc["game_files"]?.array ?? []).enumerated() {
            guard let path = edit["path"]?.string, let pointer = edit["pointer"]?.string,
                  let from = edit["from"]?.string, let to = edit["to"]?.string, let why = edit["why"]?.string else {
                throw ApplyError("game_files[\(i)] is missing path, pointer, from, to or why")
            }
            guard passes(edit, "game file \(path)") else { continue }
            actions.append(.gameFile(.init(
                path: try windowsPath(path, field: "game_files[\(i)].path"),
                pointer: pointer, from: from, to: to,
                backupAs: try edit["backup_as"]?.string.map { try windowsPath($0, field: "game_files[\(i)].backup_as") },
                why: why)))
        }

        if let wanted = doc["prefix"]?["windows_version"]?.string {
            if let version = WindowsVersion.named(wanted) {
                actions.append(.windowsVersion(version))
            } else {
                actions.append(.skipped(what: "windows version \(wanted)",
                                        reason: "Amphora only knows \(WindowsVersion.all.map(\.id).joined(separator: ", "))"))
            }
        }
        if case .object(let env)? = doc["prefix"]?["env"], !env.isEmpty {
            var values: [String: String] = [:]
            for name in env.keys.sorted() {
                guard let raw = env[name]?.string else { continue }
                values[name] = try resolved(raw, field: "prefix.env.\(name)")
            }
            if !values.isEmpty { actions.append(.environment(values)) }
        }
        if let keep = doc["prefix"]?["must_stay_enabled"]?.array?.compactMap(\.string), !keep.isEmpty {
            notes.append("the recipe says these must stay enabled: \(keep.joined(separator: ", "))")
        }
        if let open = doc["unverified"]?.array, !open.isEmpty {
            notes.append("the recipe still has \(open.count) unverified claim(s)")
        }
        if let want = requires?["disk_gb"]?.number, let free = system.freeDiskBytes,
           Double(free) / 1_073_741_824 < want {
            notes.append("the recipe wants \(Int(want)) GiB and this volume has \(DoctorReport.gib(free))")
        }

        return ApplyPlan(recipeID: id, bottleName: bottle.name, engineID: engine.receipt.id,
                         actions: actions, notes: notes)
    }

    // MARK: - Apply

    /// Runs a plan. Returns how many changes were made; an action that was
    /// already in place is reported and not counted.
    @discardableResult
    public static func apply(_ plan: ApplyPlan, bottle: Bottle,
                             engine: (receipt: EngineReceipt, directory: URL),
                             downloads: URL = AmphoraPaths.downloads,
                             log: @escaping @Sendable (String) -> Void) throws -> Int {
        try Rosetta.require()
        try HomeIsolation.isolate(prefix: bottle.url, log: log)
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        let environment = BottleManager.environment(prefix: bottle.url)
        var applied = 0

        func reg(_ key: String, _ name: String, _ type: String, _ data: String) throws {
            guard let result = Shell.run(wine.path, ["reg", "add", key, "/v", name, "/t", type, "/d", data, "/f"],
                                         environment: environment, timeout: 60), result.status == 0 else {
                throw ApplyError("could not write \(key)\\\(name)")
            }
        }

        for action in plan.actions {
            switch action {
            case .skipped(let what, let reason):
                log("skip     \(what): \(reason)")

            case .registry(let key, let name, let value, let type):
                try reg(key, name, type, value)
                log("registry \(key)\\\(name) = \(value.isEmpty ? "(empty)" : value)")
                applied += 1

            case .dllOverrides(let key, let values):
                for name in values.keys.sorted() {
                    try reg(key, name, "REG_SZ", values[name]!)
                }
                let shown = values.keys.sorted().map { "\($0)=\(values[$0]!.isEmpty ? "disabled" : values[$0]!)" }
                log("override \(key): \(shown.joined(separator: ", "))")
                applied += 1

            case .environment(let values):
                guard var config = AmphoraBottleConfig.load(from: bottle.url) else {
                    throw ApplyError("bottle \"\(bottle.name)\" has no amphora-bottle.json to keep environment in")
                }
                config.environment = (config.environment ?? [:]).merging(values) { $1 }
                try config.write(to: bottle.url)
                log("env      kept in the bottle: " + values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: " "))
                applied += 1

            case .windowsVersion(let version):
                for write in version.writes {
                    try reg(write.key, write.name, write.type, write.data)
                }
                for removal in version.removals {
                    // A value that was never there is the normal case.
                    _ = Shell.run(wine.path, ["reg", "delete", removal.key, "/v", removal.name, "/f"],
                                  environment: environment, timeout: 60)
                }
                log("windows  this bottle now reports \(version.name) (\(version.currentVersion).\(version.build))")
                applied += 1

            case .placeDXVK:
                guard let payload = GraphicsLayers.dxvkPayload(engineDirectory: engine.directory) else {
                    throw ApplyError("\(engine.receipt.id) carries no DXVK payload")
                }
                let placement = try GraphicsLayers.placeDXVK(payload: payload, prefix: bottle.url, log: log)
                log("graphics DXVK from \(engine.receipt.id): \(placement.placed) DLL(s) placed")
                if let backup = placement.backup { log("         originals kept in \(ReportRenderer.tilde(backup.path))") }
                applied += 1

            case .gameFile(let edit):
                if try applyGameFile(edit, bottle: bottle, log: log) { applied += 1 }

            case .artifact(let artifact):
                try installArtifact(artifact, bottle: bottle, downloads: downloads, log: log)
                applied += 1
            }
        }

        try record(plan: plan, bottle: bottle)
        return applied
    }

    /// Returns false when the file already holds the recipe's value.
    private static func applyGameFile(_ edit: ApplyPlan.GameFileEdit, bottle: Bottle,
                                      log: @Sendable (String) -> Void) throws -> Bool {
        let fm = FileManager.default
        guard let file = WindowsPath.hostURL(for: edit.path, prefix: bottle.url), fm.fileExists(atPath: file.path) else {
            throw ApplyError("\(edit.path) does not exist in bottle \"\(bottle.name)\"")
        }
        if let backupPath = edit.backupAs, let backup = WindowsPath.hostURL(for: backupPath, prefix: bottle.url),
           !fm.fileExists(atPath: backup.path) {
            try fm.copyItem(at: file, to: backup)
            log("backup   \(edit.path) → \(backupPath)")
        }
        guard try JSONFileEdit.apply(at: file, pointer: edit.pointer, from: edit.from, to: edit.to) else {
            log("config   \(edit.path) \(edit.pointer) is already \"\(edit.to)\"")
            return false
        }
        log("config   \(edit.path) \(edit.pointer): \"\(edit.from)\" → \"\(edit.to)\" (\(edit.why))")
        return true
    }

    private static func installArtifact(_ artifact: ApplyPlan.Artifact, bottle: Bottle, downloads: URL,
                                        log: @escaping @Sendable (String) -> Void) throws {
        let fm = FileManager.default
        guard let destination = WindowsPath.hostURL(for: artifact.installTo, prefix: bottle.url) else {
            throw ApplyError("cannot resolve \(artifact.installTo) inside bottle \"\(bottle.name)\"")
        }
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let cached = downloads.appendingPathComponent("\(artifact.id)-\(artifact.url.lastPathComponent)")
        if !fm.fileExists(atPath: cached.path) || (try? EngineInstaller.sha256(of: cached)) != artifact.sha256 {
            log("download \(artifact.url.absoluteString)")
            try EngineInstaller.download(artifact.url, to: cached, expectedSize: 0, log: log)
        }
        let digest = try EngineInstaller.sha256(of: cached)
        guard digest == artifact.sha256 else {
            try? fm.removeItem(at: cached)
            throw ApplyError("sha256 mismatch for artifact \(artifact.id): expected \(artifact.sha256), got \(digest). The download was deleted.")
        }
        log("verify   \(artifact.id) sha256 matches")

        var source = cached
        var staging: URL?
        if let member = artifact.archiveMember {
            let directory = downloads.appendingPathComponent("\(artifact.id)-\(UUID().uuidString.prefix(8))")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            staging = directory
            source = try extract(member: member, from: cached, into: directory)
        }
        defer { if let staging { try? fm.removeItem(at: staging) } }

        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            if let backupName = artifact.backupOriginalAs {
                let backup = destination.deletingLastPathComponent().appendingPathComponent(backupName)
                if !fm.fileExists(atPath: backup.path) {
                    try fm.copyItem(at: destination, to: backup)
                    log("backup   \(artifact.installTo) → \(backupName)")
                }
            }
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
        log("install  \(artifact.id) → \(artifact.installTo)")
    }

    /// Pulls one member out of a zip or tarball. Both tools ship with macOS.
    private static func extract(member: String, from archive: URL, into directory: URL) throws -> URL {
        let name = member.split(separator: "/").last.map(String.init) ?? member
        let lower = archive.lastPathComponent.lowercased()
        let result: Shell.Result?
        if lower.hasSuffix(".zip") {
            // -j drops the member's folders, so the file lands next to nothing else.
            result = Shell.run("/usr/bin/unzip", ["-o", "-j", archive.path, member, "-d", directory.path], timeout: 300)
        } else {
            result = Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", directory.path, member], timeout: 300)
        }
        guard let result, result.status == 0 else {
            throw ApplyError("could not read \(member) out of \(archive.lastPathComponent)")
        }
        let direct = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        let nested = directory.appendingPathComponent(member)
        guard FileManager.default.fileExists(atPath: nested.path) else {
            throw ApplyError("\(member) was not in \(archive.lastPathComponent)")
        }
        return nested
    }

    /// What was applied, next to the bottle it was applied to.
    private static func record(plan: ApplyPlan, bottle: Bottle) throws {
        let file = bottle.url.appendingPathComponent("amphora-applied.json")
        var entries = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any] ?? [:]
        entries[plan.recipeID] = [
            "appliedAt": ISO8601DateFormatter().string(from: Date()),
            "engine": plan.engineID,
            "actions": plan.actions.compactMap(\.summary),
        ]
        let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: file)
    }
}

/// One string value inside a JSON file, changed in place.
///
/// The file belongs to the game, so it is edited as text rather than reparsed
/// and rewritten: rewriting The Witcher 3's launcher-configuration.json turned
/// its CRLF line endings into LF the first time this was done by hand
/// (2026-09-14). The value is located by its key and its expected content, and
/// the result has to parse as JSON before anything is written.
enum JSONFileEdit {
    /// True when the file changed, false when it already held `to`.
    static func apply(at url: URL, pointer: String, from: String, to: String) throws -> Bool {
        let data = try Data(contentsOf: url)
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw RecipeApplier.ApplyError("\(url.lastPathComponent) is not valid JSON")
        }
        let current = value(at: pointer, in: object)
        if current == to { return false }
        guard current == from else {
            let found = current.map { "\"\($0)\"" } ?? "no string"
            throw RecipeApplier.ApplyError("\(url.lastPathComponent) holds \(found) at \(pointer); the recipe expects \"\(from)\"")
        }
        guard let key = pointer.split(separator: "/").last.map(unescape) else {
            throw RecipeApplier.ApplyError("\(pointer) names no key")
        }

        var text = String(decoding: data, as: UTF8.self)
        let pattern = "(\"\(NSRegularExpression.escapedPattern(for: key))\"\\s*:\\s*)\"\(NSRegularExpression.escapedPattern(for: from))\""
        let regex = try NSRegularExpression(pattern: pattern)
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let whole = Range(matches[0].range, in: text),
              let keyPart = Range(matches[0].range(at: 1), in: text) else {
            throw RecipeApplier.ApplyError("\(url.lastPathComponent) has \(matches.count) places that could be \(pointer); apply will not guess")
        }
        text.replaceSubrange(whole, with: String(text[keyPart]) + "\"\(escaped(to))\"")

        let edited = Data(text.utf8)
        guard let check = try? JSONSerialization.jsonObject(with: edited), value(at: pointer, in: check) == to else {
            throw RecipeApplier.ApplyError("the edit would not have left \(url.lastPathComponent) valid; nothing was written")
        }
        try edited.write(to: url)
        return true
    }

    /// String values that differ between two JSON documents, as pointers.
    /// Structure that changed shape is left out: export can describe a value
    /// that was edited, not a file that was rewritten.
    static func differences(from old: Any, to new: Any, at pointer: String = "") -> [(pointer: String, from: String, to: String)] {
        if let oldString = old as? String, let newString = new as? String {
            return oldString == newString ? [] : [(pointer, oldString, newString)]
        }
        if let oldObject = old as? [String: Any], let newObject = new as? [String: Any] {
            return oldObject.keys.sorted().flatMap { key -> [(pointer: String, from: String, to: String)] in
                guard let newValue = newObject[key] else { return [] }
                let escaped = key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                return differences(from: oldObject[key]!, to: newValue, at: "\(pointer)/\(escaped)")
            }
        }
        if let oldArray = old as? [Any], let newArray = new as? [Any] {
            return (0..<min(oldArray.count, newArray.count)).flatMap {
                differences(from: oldArray[$0], to: newArray[$0], at: "\(pointer)/\($0)")
            }
        }
        return []
    }

    /// RFC 6901, for string values only.
    static func value(at pointer: String, in object: Any) -> String? {
        var node: Any? = object
        for raw in pointer.split(separator: "/") {
            let token = unescape(raw)
            if let dictionary = node as? [String: Any] {
                node = dictionary[token]
            } else if let array = node as? [Any], let index = Int(token), index >= 0, index < array.count {
                node = array[index]
            } else {
                return nil
            }
        }
        return node as? String
    }

    static func unescape(_ token: Substring) -> String {
        token.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: #"\"#, with: #"\\"#).replacingOccurrences(of: "\"", with: #"\""#)
    }
}
