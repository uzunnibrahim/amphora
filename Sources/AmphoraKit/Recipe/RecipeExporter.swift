import Foundation

/// A recipe written from what a bottle actually holds.
public struct RecipeExport: Sendable {
    public let id: String
    public let yaml: String
    /// What was read, in the order it was read, for the caller to show.
    public let findings: [String]
}

/// Turns a working bottle into a recipe.
///
/// Nobody fills in a form to describe their setup, but they will run one
/// command against the bottle where the game already works. So everything here
/// is a reading of that bottle -- the engine it was created with, the overrides
/// in its registry, the DLLs in its system32, the difference between a game's
/// config and the backup beside it -- and everything that cannot be proven by
/// reading lands in `unverified` instead of being asserted.
public enum RecipeExporter {
    public struct ExportError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public static func export(bottle: Bottle, engine: EngineReceipt, engineDirectory: URL, game: InstalledGame,
                              id: String? = nil, launchArguments: [String] = [],
                              today: String = RecipeExporter.today()) throws -> RecipeExport {
        guard bottle.kind == .amphora else {
            throw ExportError("export reads Amphora bottles; \"\(bottle.name)\" is a CrossOver bottle")
        }
        guard let gameDirectory = game.installURL, FileManager.default.fileExists(atPath: gameDirectory.path) else {
            throw ExportError("\(game.name) has no install directory inside bottle \"\(bottle.name)\"")
        }
        let slug = id ?? Self.slug(game.name)
        var findings: [String] = []
        var sources: [String] = []
        var unverified: [(path: String, why: String)] = []
        var notes: [String] = []

        sources.append("bottle \"\(bottle.name)\" was created with engine \(engine.id) (\(engine.wineVersion ?? "wine version unrecorded")), from its amphora-bottle.json")
        findings.append("engine   \(engine.id) (\(engine.backend))")

        // The game, as its store's own manifest describes it.
        var storeLines: [String]
        if let appID = game.steamAppID {
            var lines = ["    - store: steam", "      steam_appid: \(appID)"]
            if let hint = Self.steamInstallHint(game.installWindowsPath) {
                lines.append("      install_dir_hint: \(quoted(hint))")
            }
            storeLines = lines
            sources.append("Steam appmanifest \(appID) in the bottle: name \(quoted(game.name))"
                           + (game.sizeBytes.map { ", SizeOnDisk \($0) B" } ?? ""))
        } else if let appName = game.epicAppName {
            storeLines = ["    - store: epic", "      epic_app_name: \(quoted(appName))"]
            if let hint = game.installWindowsPath?.split(separator: "\\").last.map(String.init) {
                storeLines.append("      install_dir_hint: \(quoted(hint))")
            }
            sources.append("Epic manifest in the bottle: AppName \(quoted(appName)), DisplayName \(quoted(game.name))"
                           + (game.sizeBytes.map { ", InstallSize \($0) B" } ?? ""))
        } else {
            throw ExportError("\(game.name) has no store id to write down")
        }
        findings.append("game     \(game.name)")

        // Overrides that belong to this game: an AppDefaults key counts only
        // when an executable of that name is in the game's own folder, which is
        // what keeps a shared bottle's Steam client out of the recipe.
        let executables = Self.executableNames(in: gameDirectory)
        let registry = (try? String(contentsOf: bottle.url.appendingPathComponent("user.reg"), encoding: .utf8))
            .map(WineRegistry.parse) ?? [:]
        var overrideGroups: [(scope: String, values: [(name: String, mode: String)])] = []
        for key in registry.keys.sorted() {
            guard key.hasSuffix(#"\DllOverrides"#), let values = registry[key] else { continue }
            let modes = values.compactMapValues { value -> String? in
                if case .string(let mode) = value { return mode }
                return nil
            }
            guard !modes.isEmpty else { continue }
            if key == #"Software\Wine\DllOverrides"# {
                notes.append("the bottle also carries prefix-wide DLL overrides (\(modes.keys.sorted().joined(separator: ", "))); they are not in this recipe, because they belong to the bottle rather than to this game")
                continue
            }
            let parts = key.split(separator: "\\").map(String.init)
            guard parts.count == 5, parts[2] == "AppDefaults", executables.contains(parts[3].lowercased()) else { continue }
            overrideGroups.append((scope: "app:\(parts[3])", values: modes.keys.sorted().map { ($0, modes[$0]!) }))
            let shown = modes.keys.sorted().map { "\($0)=\(modes[$0]!.isEmpty ? "(disabled)" : modes[$0]!)" }
            sources.append("user.reg holds HKCU\\Software\\Wine\\AppDefaults\\\(parts[3])\\DllOverrides with \(shown.joined(separator: ", "))")
            findings.append("override \(parts[3]): \(modes.keys.sorted().joined(separator: ", "))")
        }

        // Which graphics stack the bottle is actually set up for.
        var stack = "wined3d"
        if let payload = GraphicsLayers.dxvkPayload(engineDirectory: engineDirectory) {
            let system32 = bottle.url.appendingPathComponent("drive_c/windows/system32")
            let placed = ["d3d11.dll", "d3d10core.dll"].filter { name in
                FileManager.default.contentsEqual(atPath: payload.appendingPathComponent("x64/\(name)").path,
                                                  andPath: system32.appendingPathComponent(name).path)
            }
            if !placed.isEmpty {
                stack = "dxvk"
                sources.append("drive_c/windows/system32/\(placed.joined(separator: " and ")) \(placed.count == 1 ? "is" : "are") byte-identical to the engine's Libraries/DXVK/x64")
                findings.append("graphics dxvk (\(placed.count) DLL(s) match the engine's)")
            }
        }
        if stack == "wined3d" {
            findings.append("graphics wined3d (no DXVK from this engine is in the prefix)")
        }
        unverified.append(("requires.graphics.stack",
                           "Read from the DLLs in the prefix and the overrides in its registry, not from a run of the game."))

        // What Windows version the prefix answers with. A fresh prefix on this
        // engine family reports Windows 10 (10.0.19045, read from a new prefix
        // on 2026-09-15), so only something else is worth a recipe field.
        var windowsVersion: WindowsVersion?
        let systemRegistry = (try? String(contentsOf: bottle.url.appendingPathComponent("system.reg"), encoding: .utf8))
            .map(WineRegistry.parse) ?? [:]
        if case .string(let build)? = WineRegistry.find(#"Software\Microsoft\Windows NT\CurrentVersion"#, in: systemRegistry)?["CurrentBuild"],
           let version = WindowsVersion.all.first(where: { String($0.build) == build }) {
            if version.id == "win10" {
                notes.append("the bottle reports Windows 10, which is what a fresh prefix reports here, so the recipe does not ask for a version")
            } else {
                windowsVersion = version
                sources.append("the bottle's registry reports \(version.name): CurrentBuild \(version.build) under Software\\Microsoft\\Windows NT\\CurrentVersion")
                findings.append("windows  \(version.name)")
                unverified.append(("prefix.windows_version",
                                   "Read from the prefix. Whether the game needs this version, or it was set for something else in the same bottle, was not tested."))
            }
        }

        // Variables the bottle carries for every program inside it.
        var bottleEnvironment: [String: String] = [:]
        if let stored = AmphoraBottleConfig.load(from: bottle.url)?.environment, !stored.isEmpty {
            // The format names variables the way the schema does; anything else
            // is reported rather than written into a recipe that would not verify.
            let allowed = try! NSRegularExpression(pattern: "^[A-Z_][A-Z0-9_]*$")
            for name in stored.keys.sorted() {
                if allowed.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil {
                    bottleEnvironment[name] = stored[name]
                } else {
                    notes.append("the bottle carries a variable the recipe format cannot name (\(name)), so it is not in this recipe")
                }
            }
            if !bottleEnvironment.isEmpty {
                sources.append("the bottle's amphora-bottle.json carries \(bottleEnvironment.keys.sorted().joined(separator: ", "))")
                findings.append("env      \(bottleEnvironment.keys.sorted().joined(separator: ", "))")
                unverified.append(("prefix.env",
                                   "Read from the bottle. Which program in it needs these, and whether this game needs them at all, was not tested."))
            }
        }

        // What was changed inside the game's own files, found by comparing each
        // file with the backup Amphora left beside it.
        var gameFiles: [(path: String, pointer: String, from: String, to: String, backup: String)] = []
        for backup in Self.backups(in: gameDirectory) {
            let original = backup.deletingPathExtension()
            guard original.pathExtension.lowercased() == "json" else {
                notes.append("\(backup.lastPathComponent) is a backup export cannot read: version 1 of the format describes JSON values only")
                continue
            }
            guard let oldData = try? Data(contentsOf: backup), let newData = try? Data(contentsOf: original),
                  let old = try? JSONSerialization.jsonObject(with: oldData),
                  let new = try? JSONSerialization.jsonObject(with: newData) else { continue }
            for difference in JSONFileEdit.differences(from: old, to: new) {
                gameFiles.append((path: "$GAME_DIR/" + Self.relativePath(original, under: gameDirectory),
                                  pointer: difference.pointer, from: difference.from, to: difference.to,
                                  backup: "$GAME_DIR/" + Self.relativePath(backup, under: gameDirectory)))
                sources.append("\(original.lastPathComponent) differs from the backup beside it at \(difference.pointer): \(quoted(difference.from)) became \(quoted(difference.to))")
                findings.append("config   \(original.lastPathComponent) \(difference.pointer)")
            }
        }
        for index in gameFiles.indices {
            unverified.append(("game_files[\(index)]",
                               "Found by comparing the file with the backup beside it. Why the value was changed is not recorded in the bottle, and whether the game needs it was not tested here."))
            unverified.append(("game_files[\(index)].reinstall_after",
                               "An inference, not a measurement: the file is inside the store's own install directory, so an update or a verify-integrity run is expected to put the shipped value back. Nobody watched that happen here."))
        }

        // How the game is started.
        var launchLines: [String] = []
        if let appID = game.steamAppID {
            // The appid is the store's own, out of the appmanifest, so it holds
            // wherever the recipe is applied. Whether this bottle happens to
            // have the client to hand it to is a property of the bottle, not of
            // the game: a recipe that names no way to start the game is worth
            // less than one that names it and says nobody has tried it here.
            let hasClient = StoreInstaller.installedClient(.steam, in: bottle) != nil
            launchLines = ["launch:", "  target:", "    kind: steam_app", "    steam_appid: \(appID)"]
            if !hasClient {
                unverified.append(("launch.target",
                                   "Read from the store's manifest. This bottle has no Steam client, so nothing here started the game, and any argument it needs is unknown."))
                notes.append("the target was read from the appmanifest, not used: this bottle has no Steam client. Install one where the recipe is applied.")
            }
            if !launchArguments.isEmpty {
                launchLines.append("    args:")
                launchLines += launchArguments.map { "      - \(quoted($0))" }
                sources.append("the launch options saved for this game in Amphora are \(launchArguments.joined(separator: " "))")
                unverified.append(("launch.target.args",
                                   "These are the arguments saved for the game in Amphora, not arguments a recorded test proved necessary."))
            }
            findings.append("launch   steam_app \(appID)\(launchArguments.isEmpty ? "" : " " + launchArguments.joined(separator: " "))")
        } else if let executable = game.launchExecutable, !executable.isEmpty {
            launchLines = ["launch:", "  target:", "    kind: exe",
                           "    exe: \(quoted("$GAME_DIR/" + executable.replacingOccurrences(of: "\\", with: "/")))"]
            if let process = game.gameProcess, !process.isEmpty {
                launchLines.append("    main_process: \(quoted(process))")
            }
            sources.append("the store's manifest names \(quoted(executable)) as the launch executable"
                           + (game.gameProcess.map { " and \(quoted($0)) as the game's process" } ?? ""))
            findings.append("launch   exe \(executable)")
        } else {
            notes.append("no launch target: the store's manifest names neither an executable nor an appid. Add one by hand before this recipe can start the game.")
        }
        if game.steamAppID != nil, launchLines.isEmpty == false, !launchLines.contains(where: { $0.contains("main_process") }) {
            notes.append("launch.target has no main_process: export cannot tell which executable is the game itself, so launch will not watch for it until someone fills it in.")
        }

        notes.append("Exported by `amphora export` from bottle \"\(bottle.name)\" on \(today). Every field is a reading of that bottle, so the whole recipe is a starting point: run the game from it, then record what the run proved.")
        notes.append("profiles[] is empty because no frame rate was measured. A profile needs a chip, a resolution, a preset and a date.")

        // Build the document.
        var lines: [String] = ["schema: 1", "id: \(slug)", ""]
        lines += ["game:", "  name: \(quoted(game.name))", "  stores:"] + storeLines + [""]
        lines += ["requires:", "  engine:", "    backend: \(engine.backend)",
                  "  graphics:", "    stack: \(stack)", "    source: bundled-with-engine",
                  "  rosetta2: true"]
        if let size = game.sizeBytes, size > 0 {
            lines.append("  disk_gb: \(Int((Double(size) / 1_000_000_000).rounded(.up)))")
        }
        lines.append("")
        let hasPrefixSection = windowsVersion != nil || !bottleEnvironment.isEmpty || !overrideGroups.isEmpty
        if hasPrefixSection {
            lines.append("prefix:")
        }
        if let windowsVersion {
            lines.append("  windows_version: \(windowsVersion.id)")
        }
        if !bottleEnvironment.isEmpty {
            lines.append("  env:")
            lines += bottleEnvironment.keys.sorted().map { "    \($0): \(quoted(bottleEnvironment[$0]!))" }
        }
        if !overrideGroups.isEmpty {
            lines.append("  dll_overrides:")
            for group in overrideGroups {
                lines.append("    - scope: \(group.scope)")
                lines.append("      overrides:")
                lines += group.values.map { "        \($0.name): \(quoted($0.mode))" }
            }
            for index in overrideGroups.indices {
                unverified.append(("prefix.dll_overrides[\(index)]",
                                   "Read from the bottle's registry. Which of these the game needs, and which are left over from something else, was not tested."))
            }
        }
        if hasPrefixSection { lines.append("") }
        if !gameFiles.isEmpty {
            lines.append("game_files:")
            for file in gameFiles {
                lines += ["  - path: \(quoted(file.path))",
                          "    pointer: \(quoted(file.pointer))",
                          "    from: \(quoted(file.from))",
                          "    to: \(quoted(file.to))",
                          "    backup_as: \(quoted(file.backup))",
                          // The file sits in a directory the store owns, so an
                          // update or a verify-integrity run puts the shipped
                          // value back. That is a property of the store, not of
                          // this game, but it is still an inference: unverified
                          // carries it.
                          "    reinstall_after:", "      - game_update", "      - verify_integrity",
                          "    why: \(quoted("Changed in the bottle before this recipe was exported; the backup beside the file is what the game shipped."))"]
            }
            lines.append("")
        }
        if !launchLines.isEmpty { lines += launchLines + [""] }

        lines.append("sources:")
        for claim in sources {
            lines += ["  - claim: \(quoted(claim))", "    kind: local-measurement", "    accessed_on: \(quoted(today))"]
        }
        if !unverified.isEmpty {
            lines.append("")
            lines.append("unverified:")
            for entry in unverified {
                lines += ["  - path: \(entry.path)", "    why: \(quoted(entry.why))"]
            }
        }
        lines.append("")
        lines.append("notes:")
        lines += notes.map { "  - \(quoted($0))" }

        let yaml = lines.joined(separator: "\n") + "\n"
        let errors = RecipeVerifier(today: Self.components(today) ?? Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date()))
            .verify(text: yaml, fileName: "\(slug).yaml")
            .filter { $0.severity == .error }
        guard errors.isEmpty else {
            throw ExportError("the exported recipe does not verify, which is a bug in export: "
                              + errors.map { "\($0.location): \($0.message)" }.joined(separator: "; "))
        }
        return RecipeExport(id: slug, yaml: yaml, findings: findings)
    }

    // MARK: - Reading the bottle

    /// Executable names anywhere under the game's folder, lowercased. Depth is
    /// capped: a game folder can hold a hundred thousand files.
    static func executableNames(in directory: URL, maximumDepth: Int = 4) -> Set<String> {
        var names: Set<String> = []
        var levels: [[URL]] = [[directory]]
        for _ in 0..<maximumDepth {
            var next: [URL] = []
            for folder in levels.last ?? [] {
                for entry in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                    if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        next.append(entry)
                    } else if entry.pathExtension.lowercased() == "exe" {
                        names.insert(entry.lastPathComponent.lowercased())
                    }
                }
            }
            if next.isEmpty { break }
            levels.append(next)
        }
        return names
    }

    /// The backups apply leaves beside a file it changed.
    static func backups(in directory: URL, maximumDepth: Int = 3) -> [URL] {
        var found: [URL] = []
        var levels: [[URL]] = [[directory]]
        for _ in 0..<maximumDepth {
            var next: [URL] = []
            for folder in levels.last ?? [] {
                for entry in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                    if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        next.append(entry)
                    } else if entry.lastPathComponent.hasSuffix(".amphora-backup") {
                        found.append(entry)
                    }
                }
            }
            if next.isEmpty { break }
            levels.append(next)
        }
        return found.sorted { $0.path < $1.path }
    }

    // MARK: - Helpers

    static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        for character in lowered {
            // The schema's id is ASCII only; "ü" is a letter and not allowed.
            if character.isASCII, character.isLetter || character.isNumber {
                out.append(character)
            } else if !out.hasSuffix("-") {
                out.append("-")
            }
        }
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "exported-recipe" : out
    }

    /// `steamapps/common/The Witcher 3` out of the game's Windows path.
    static func steamInstallHint(_ windowsPath: String?) -> String? {
        guard let windowsPath, let range = windowsPath.range(of: #"\steamapps\"#) else { return nil }
        return windowsPath[range.lowerBound...].dropFirst().replacingOccurrences(of: "\\", with: "/")
    }

    static func relativePath(_ url: URL, under directory: URL) -> String {
        let base = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(base.count + 1))
    }

    static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: #"\"#, with: #"\\"#).replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func today(_ date: Date = Date()) -> String {
        // Recipe dates are Gregorian whatever calendar this Mac is set to.
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    static func components(_ day: String) -> DateComponents? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return DateComponents(year: parts[0], month: parts[1], day: parts[2])
    }
}
