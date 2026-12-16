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
        // Folders only: Finder leaves a .DS_Store here, which sorts first.
        let users = bottle.url.appendingPathComponent("drive_c/users")
        let userFolder = ((try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? [])
            .sorted().first { name in
                var isDirectory: ObjCBool = false
                return name != "Public" && !name.hasPrefix(".")
                    && FileManager.default.fileExists(atPath: users.appendingPathComponent(name).path,
                                                      isDirectory: &isDirectory) && isDirectory.boolValue
            }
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
            let value = entry["value"]?.string ?? entry["value"]?.intValue.map(String.init) ?? ""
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
                // These decide which Wine runs, against which prefix, and what
                // is loaded into it. They are Amphora's to set, not a recipe's.
                guard !Self.reservedVariables.contains(name), !name.hasPrefix("DYLD_"), !name.hasPrefix("LD_") else {
                    throw ApplyError("prefix.env.\(name) is not a variable a recipe may set")
                }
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
            notes.append("the recipe wants \(String(format: "%.0f", want)) GiB and this volume has \(DoctorReport.gib(free))")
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
        // What an earlier apply of this recipe replaced is still the original.
        // Starting empty would record the recipe's own values as "before", and
        // undo would then put the recipe back instead of taking it out.
        var rollback = AppliedRecipe.all(in: bottle)[plan.recipeID]?.rollback ?? Rollback()

        /// Remembers what a value held, the first time this recipe touches it.
        func remember(_ key: String, _ name: String, onlyIfPresent: Bool = false) {
            guard !rollback.registry.contains(where: { $0.key == key && $0.name == name }) else { return }
            let before = readRegistry(key: key, name: name, wine: wine, environment: environment)
            if onlyIfPresent && before == nil { return }
            rollback.registry.append(.init(key: key, name: name, type: before?.type, data: before?.data))
        }

        /// Writes a value, remembering what was there so undo can put it back.
        func reg(_ key: String, _ name: String, _ type: String, _ data: String) throws {
            remember(key, name)
            guard let result = Shell.run(wine.path, ["reg", "add", key, "/v", name, "/t", type, "/d", data, "/f"],
                                         environment: environment, timeout: 60), result.status == 0 else {
                throw ApplyError("could not write \(key)\\\(name)")
            }
        }

        func regDelete(_ key: String, _ name: String) {
            remember(key, name, onlyIfPresent: true)
            // A value that was never there is the normal case.
            _ = Shell.run(wine.path, ["reg", "delete", key, "/v", name, "/f"], environment: environment, timeout: 60)
        }

        // If a later step fails, what the earlier ones wrote is still in the
        // bottle. Without a record of it there is nothing undo can put back.
        var completed = false
        defer {
            if !completed, rollback != Rollback() {
                try? record(plan: plan, bottle: bottle, rollback: rollback, partial: true)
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
                let before = config.environment ?? [:]
                for name in values.keys.sorted()
                where rollback.environment[name] == nil && !rollback.environmentAdded.contains(name) {
                    if let previous = before[name] { rollback.environment[name] = previous }
                    else { rollback.environmentAdded.append(name) }
                }
                config.environment = before.merging(values) { $1 }
                try config.write(to: bottle.url)
                log("env      kept in the bottle: " + values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: " "))
                applied += 1

            case .windowsVersion(let version):
                for write in version.writes {
                    try reg(write.key, write.name, write.type, write.data)
                }
                for removal in version.removals {
                    regDelete(removal.key, removal.name)
                }
                log("windows  this bottle now reports \(version.name) (\(version.currentVersion).\(version.build))")
                applied += 1

            case .placeDXVK:
                guard let payload = GraphicsLayers.dxvkPayload(engineDirectory: engine.directory) else {
                    throw ApplyError("\(engine.receipt.id) carries no DXVK payload")
                }
                let placement = try GraphicsLayers.placeDXVK(payload: payload, prefix: bottle.url, log: log)
                rollback.placedDXVK = true
                log("graphics DXVK from \(engine.receipt.id): \(placement.placed) DLL(s) placed")
                if let backup = placement.backup { log("         originals kept in \(ReportRenderer.tilde(backup.path))") }
                applied += 1

            case .gameFile(let edit):
                let changed = try applyGameFile(edit, bottle: bottle, log: log)
                if changed { applied += 1 }
                let known = rollback.gameFiles.contains { $0.path == edit.path && $0.pointer == edit.pointer }
                // A value that already held the recipe's setting was not this
                // recipe's doing, so there is nothing of its to put back.
                if !known, changed || edit.backupAs != nil {
                    rollback.gameFiles.append(.init(path: edit.path, backup: edit.backupAs,
                                                    pointer: edit.pointer, from: edit.from, to: edit.to))
                }

            case .artifact(let artifact):
                let replaced = try installArtifact(artifact, bottle: bottle, downloads: downloads, log: log)
                if !(rollback.artifacts ?? []).contains(where: { $0.installTo == artifact.installTo }) {
                    rollback.artifacts = (rollback.artifacts ?? [])
                        + [.init(installTo: artifact.installTo, backup: artifact.backupOriginalAs, replaced: replaced)]
                }
                applied += 1
            }
        }

        try record(plan: plan, bottle: bottle, rollback: rollback, partial: false)
        completed = true
        return applied
    }

    /// Puts back what a recipe changed, from what apply wrote down when it made
    /// the change. DXVK stays where it is: by now other programs in the bottle
    /// may be drawing through it.
    @discardableResult
    public static func undo(recipeID: String, bottle: Bottle, engine: (receipt: EngineReceipt, directory: URL),
                            log: @escaping @Sendable (String) -> Void) throws -> Int {
        var entries = AppliedRecipe.all(in: bottle)
        guard let entry = entries[recipeID] else {
            throw ApplyError("\"\(bottle.name)\" has no record of \(recipeID) being applied")
        }
        guard let rollback = entry.rollback else {
            throw ApplyError("\(recipeID) was applied on \(entry.appliedAt), before Amphora recorded what it replaced; nothing can be put back automatically")
        }
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        let environment = BottleManager.environment(prefix: bottle.url)
        let fm = FileManager.default
        var undone = 0

        // Only the registry needs Wine; a recipe that changed nothing there can
        // be undone on a Mac that cannot run Intel code at all.
        if !rollback.registry.isEmpty { try Rosetta.require() }
        // Last written, first put back.
        for value in rollback.registry.reversed() {
            if let type = value.type, let data = value.data {
                guard let result = Shell.run(wine.path, ["reg", "add", value.key, "/v", value.name, "/t", type, "/d", data, "/f"],
                                             environment: environment, timeout: 60), result.status == 0 else {
                    throw ApplyError("could not put \(value.key)\\\(value.name) back")
                }
                log("restore  \(value.key)\\\(value.name) = \(data.isEmpty ? "(empty)" : data)")
            } else {
                _ = Shell.run(wine.path, ["reg", "delete", value.key, "/v", value.name, "/f"],
                              environment: environment, timeout: 60)
                log("remove   \(value.key)\\\(value.name), which the recipe added")
            }
            undone += 1
        }

        if !rollback.environment.isEmpty || !rollback.environmentAdded.isEmpty {
            if var config = AmphoraBottleConfig.load(from: bottle.url) {
                var values = config.environment ?? [:]
                for name in rollback.environmentAdded { values.removeValue(forKey: name) }
                for (name, previous) in rollback.environment { values[name] = previous }
                config.environment = values.isEmpty ? nil : values
                try config.write(to: bottle.url)
                log("env      put back what the bottle had")
                undone += 1
            }
        }

        for file in rollback.gameFiles.reversed() {
            let path = try confined(file.path, in: bottle)
            // The one value first: the game may have rewritten the rest of its
            // config since, and a whole-file restore would take that with it.
            if let pointer = file.pointer, let from = file.from, let to = file.to, fm.fileExists(atPath: path.path),
               let changed = try? JSONFileEdit.apply(at: path, pointer: pointer, from: to, to: from) {
                log(changed ? "restore  \(file.path) \(pointer): \"\(to)\" → \"\(from)\""
                            : "note     \(file.path) \(pointer) is already \"\(from)\"")
                if changed { undone += 1 }
                continue
            }
            guard let backup = try file.backup.map({ try confined($0, in: bottle) }),
                  fm.fileExists(atPath: backup.path) else {
                log("note     \(file.path) has no backup beside it any more; left as it is")
                continue
            }
            if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
            try fm.copyItem(at: backup, to: path)
            log("restore  \(file.path) from the backup beside it")
            undone += 1
        }

        for artifact in (rollback.artifacts ?? []).reversed() {
            let installed = try confined(artifact.installTo, in: bottle)
            let kept = artifact.backup.map { installed.deletingLastPathComponent().appendingPathComponent($0) }
            if let kept, fm.fileExists(atPath: kept.path) {
                if fm.fileExists(atPath: installed.path) { try fm.removeItem(at: installed) }
                try fm.moveItem(at: kept, to: installed)
                log("restore  \(artifact.installTo) from \(kept.lastPathComponent)")
                undone += 1
            } else if !artifact.replaced {
                if fm.fileExists(atPath: installed.path) {
                    try fm.removeItem(at: installed)
                    log("remove   \(artifact.installTo), which the recipe added")
                    undone += 1
                }
            } else {
                log("note     \(artifact.installTo) replaced a file the recipe kept no copy of; left as it is")
            }
        }

        if rollback.placedDXVK {
            log("note     the engine's DXVK stays in the bottle; its originals are under amphora-backup/")
        }

        entries.removeValue(forKey: recipeID)
        try AppliedRecipe.write(entries, to: bottle)
        return undone
    }

    /// The type and data a value holds now, or nil when it is not there.
    static func readRegistry(key: String, name: String, wine: URL, environment: [String: String]) -> (type: String, data: String)? {
        guard let result = Shell.run(wine.path, ["reg", "query", key, "/v", name], environment: environment, timeout: 60),
              result.status == 0 else { return nil }
        return parseRegistryQuery(result.output, name: name)
    }

    /// `reg query` prints the key, then `    <name>    REG_SZ    <data>`, and
    /// data can hold spaces and be empty.
    static func parseRegistryQuery(_ output: String, name: String) -> (type: String, data: String)? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(name), let type = trimmed.range(of: "REG_") else { continue }
            let rest = trimmed[type.lowerBound...]
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : "")
        }
        return nil
    }

    static let reservedVariables: Set<String> = [
        "WINEPREFIX", "WINESERVER", "WINELOADER", "WINEDLLPATH", "WINEARCH", "PATH", "HOME",
    ]

    /// A path with every symbolic link in it followed, including the part that
    /// does not exist yet.
    private static func realPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return rest.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }

    /// Where a recipe's Windows path lands on this Mac, refused unless that is
    /// inside the bottle's C: drive or the folder of a game installed in it.
    ///
    /// A recipe is somebody else's file. Without this, `..` or a drive letter
    /// the prefix maps to `/` would let one write anywhere this user can.
    static func confined(_ windowsPath: String, in bottle: Bottle) throws -> URL {
        let parts = windowsPath.split(whereSeparator: { $0 == "\\" || $0 == "/" })
        guard !parts.contains(".."), let url = WindowsPath.hostURL(for: windowsPath, prefix: bottle.url) else {
            throw ApplyError("\(windowsPath) does not name a place inside bottle \"\(bottle.name)\"")
        }
        let target = realPath(url)
        let roots = [bottle.url.appendingPathComponent("drive_c")] + bottle.games.compactMap(\.installURL)
        guard roots.contains(where: { target.hasPrefix(realPath($0) + "/") }) else {
            throw ApplyError("\(windowsPath) leaves bottle \"\(bottle.name)\", so nothing is written there")
        }
        return url
    }

    /// Returns false when the file already holds the recipe's value.
    private static func applyGameFile(_ edit: ApplyPlan.GameFileEdit, bottle: Bottle,
                                      log: @Sendable (String) -> Void) throws -> Bool {
        let fm = FileManager.default
        let file = try confined(edit.path, in: bottle)
        guard fm.fileExists(atPath: file.path) else {
            throw ApplyError("\(edit.path) does not exist in bottle \"\(bottle.name)\"")
        }
        if let backupPath = edit.backupAs, case let backup = try confined(backupPath, in: bottle),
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

    /// Returns true when a file was already where the artifact went.
    private static func installArtifact(_ artifact: ApplyPlan.Artifact, bottle: Bottle, downloads: URL,
                                        log: @escaping @Sendable (String) -> Void) throws -> Bool {
        let fm = FileManager.default
        let destination = try confined(artifact.installTo, in: bottle)
        // The backup sits beside the file it keeps, so it is a name, not a path.
        if let backupName = artifact.backupOriginalAs,
           backupName.contains("/") || backupName.contains("\\") || backupName == ".." || backupName == "." || backupName.isEmpty {
            throw ApplyError("artifact \(artifact.id): backup_original_as must be a file name, not \(backupName)")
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
        let replaced = fm.fileExists(atPath: destination.path)
        if replaced {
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
        return replaced
    }

    /// Pulls one member out of a zip or tarball. Both tools ship with macOS.
    static func extract(member: String, from archive: URL, into directory: URL) throws -> URL {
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

    /// What was applied, and what it replaced, next to the bottle it went into.
    private static func record(plan: ApplyPlan, bottle: Bottle, rollback: Rollback, partial: Bool) throws {
        var entries = AppliedRecipe.all(in: bottle)
        entries[plan.recipeID] = AppliedRecipe(appliedAt: ISO8601DateFormatter().string(from: Date()),
                                               engine: plan.engineID,
                                               actions: plan.actions.compactMap(\.summary),
                                               rollback: rollback,
                                               partial: partial ? true : nil)
        try AppliedRecipe.write(entries, to: bottle)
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
        // The file spells the value the way JSON does: a backslash is two, and
        // a slash may or may not carry one.
        let spelled = escaped(from).split(separator: "/", omittingEmptySubsequences: false)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"\\?/"#)
        let pattern = "(\"\(NSRegularExpression.escapedPattern(for: escaped(key)))\"\\s*:\\s*)\"\(spelled)\""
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
