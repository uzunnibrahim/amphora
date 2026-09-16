import Foundation

/// What `amphora launch` will do for one recipe on this machine, worked out
/// completely before anything runs so `--dry-run` shows the real thing.
public struct LaunchPlan: Sendable {
    public enum Step: Sendable, Equatable {
        case killProcess(match: String)
        case sleep(seconds: Double)
        case startExe(windowsPath: String, unlessRunning: String?)
        case waitProcess(match: String, timeoutSeconds: Int)
        case skipped(kind: String, reason: String)
    }

    public enum Target: Sendable, Equatable {
        case exe(windowsPath: String, arguments: [String], workdir: String?)
        /// Through the bottle's own Steam client, which passes the arguments on
        /// to the game -- the only way to give a Steam game arguments.
        case steamApp(appID: Int, arguments: [String])
        /// A `steam://` or `com.epicgames.launcher://` URL, with the command the
        /// bottle's own registry says opens it.
        case storeURL(url: String, arguments: [String])
    }

    public struct LaunchError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public let recipeID: String
    public let engine: EngineInstall
    public let bottle: Bottle
    public let game: InstalledGame
    public let preSteps: [Step]
    public let target: Target
    public let mainProcess: String?
    /// Worth saying, not worth stopping for.
    public let notes: [String]

    public static func make(recipe doc: JSONValue, engines: [EngineInstall], bottles: [Bottle],
                            system: SystemInfo, bottleName: String? = nil) throws -> LaunchPlan {
        let id = doc["id"]?.string ?? "?"
        let requires = doc["requires"]
        var notes: [String] = []

        let backend = requires?["engine"]?["backend"]?.string ?? "?"
        let stores = doc["game"]?["stores"]?.array ?? []
        let appids = Set(stores.compactMap { $0["steam_appid"]?.number.map { Int($0) } })
        let epicNames = Set(stores.compactMap { $0["epic_app_name"]?.string })

        // A CrossOver bottle runs whatever CrossOver is installed; an Amphora
        // bottle names the engine it was created with, and only that one.
        func engine(for bottle: Bottle) -> EngineInstall? {
            switch bottle.kind {
            case .crossover:
                return engines.first { $0.backend == "crossover" && $0.wineBinary != nil }
            case .amphora:
                return engines.first { $0.appURL.lastPathComponent == bottle.engineID && $0.wineBinary != nil }
            }
        }

        let placements: [(bottle: Bottle, game: InstalledGame, engine: EngineInstall)] = bottles
            .filter { bottleName == nil || $0.name == bottleName }
            .flatMap { bottle -> [(Bottle, InstalledGame, EngineInstall)] in
                guard let engine = engine(for: bottle) else { return [] }
                return bottle.games.filter { game in
                    (game.steamAppID.map(appids.contains) ?? false) || (game.epicAppName.map(epicNames.contains) ?? false)
                }.map { (bottle, $0, engine) }
            }
        guard !placements.isEmpty else {
            throw LaunchError(bottleName.map { "the game is not installed in bottle \"\($0)\"" }
                ?? "the game is not installed in any bottle Amphora can see")
        }
        let fitting = placements.filter { $0.engine.backend == backend }
        guard !fitting.isEmpty else {
            let found = placements.map { "\"\($0.bottle.name)\" runs \($0.engine.backend)" }.joined(separator: ", ")
            throw LaunchError("the recipe needs the \(backend) backend: \(found)")
        }
        guard fitting.count == 1 else {
            let names = fitting.map { "\"\($0.bottle.name)\"" }.joined(separator: ", ")
            throw LaunchError("the game is installed in several bottles (\(names)); pass --bottle")
        }
        let (bottle, game, engine) = fitting[0]

        for (key, wrongOrder, word) in [("min_version", ComparisonResult.orderedAscending, "at least"),
                                        ("max_version", .orderedDescending, "at most")] {
            guard let bound = requires?["engine"]?[key]?.string, bound != "UNVERIFIED" else { continue }
            guard let version = engine.engineVersion else {
                notes.append("engine version unknown, so the recipe's \(word) \(bound) could not be checked")
                continue
            }
            if Version.compare(version, bound) == wrongOrder {
                throw LaunchError("\(engine.name) \(version) is outside the recipe's range: it needs \(word) \(bound)")
            }
        }
        if game.downloadIncomplete {
            throw LaunchError("\(game.name) has not finished downloading in bottle \"\(bottle.name)\"")
        }

        let stackValue = requires?["graphics"]?["stack"]
        let stacks = stackValue?.array?.compactMap(\.string) ?? [stackValue?.string].compactMap { $0 }
        if bottle.kind == .crossover {
            if let forced = bottle.graphicsBackend {
                guard stacks.contains(forced) else {
                    throw LaunchError("bottle \"\(bottle.name)\" forces the \(forced) graphics backend but the recipe needs \(stacks.joined(separator: " or ")). Launch does not change bottles; set CX_GRAPHICS_BACKEND in its [EnvironmentVariables] or in CrossOver's bottle settings.")
                }
            } else if !stacks.isEmpty {
                notes.append("bottle \"\(bottle.name)\" leaves the graphics backend on Auto; the recipe needs \(stacks.joined(separator: " or ")), and Auto was observed choosing d3dmetal on CrossOver 26.3.0")
            }
        }
        let available = stacks.filter { stack in engine.graphics.contains { $0.stack == stack && $0.present == true } }
        guard stacks.isEmpty || !available.isEmpty else {
            throw LaunchError("\(engine.name) does not carry \(stacks.joined(separator: " or "))")
        }
        // In an Amphora bottle the stack is DLLs and overrides that apply writes;
        // launch changes nothing, so it can only point at the gap.
        if bottle.kind == .amphora, !RecipeLibrary.applied(in: bottle).contains(id) {
            notes.append("this recipe has not been applied to \"\(bottle.name)\": `amphora apply \(id)` writes its overrides and graphics stack")
        }

        let variables: [String: String] = [
            "PROGRAM_FILES": #"C:\Program Files"#,
            "PROGRAM_FILES_X86": #"C:\Program Files (x86)"#,
            "PROGRAM_DATA": #"C:\ProgramData"#,
            "DRIVE_C": "C:",
            "GAME_DIR": game.installWindowsPath ?? "",
            "BOTTLE": bottle.name,
        ]
        func windowsPath(_ raw: String, field: String) throws -> String {
            try resolve(raw, variables: variables, field: field).replacingOccurrences(of: "/", with: "\\")
        }

        let context = Condition.Context(engineVersion: engine.engineVersion, engineBackend: backend,
                                        graphicsStack: bottle.graphicsBackend ?? available.first,
                                        macosVersion: system.macOSVersion, chip: system.chip)
        var steps: [Step] = []
        for (i, step) in (doc["launch"]?["pre"]?.array ?? []).enumerated() {
            let kind = step["kind"]?.string ?? "?"
            if let text = step["condition"]?.string {
                let condition = try? Condition(text)
                switch condition?.evaluate(in: context) {
                case .some(true): break
                case .some(false):
                    steps.append(.skipped(kind: kind, reason: "condition `\(text)` is false here"))
                    continue
                case .none:
                    steps.append(.skipped(kind: kind, reason: "condition `\(text)` cannot be evaluated here"))
                    continue
                }
            }
            switch kind {
            case "kill_process":
                steps.append(.killProcess(match: step["match"]?.string ?? ""))
            case "sleep":
                steps.append(.sleep(seconds: step["seconds"]?.number ?? 0))
            case "start_exe":
                steps.append(.startExe(windowsPath: try windowsPath(step["exe"]?.string ?? "", field: "launch.pre[\(i)].exe"),
                                       unlessRunning: step["unless_running"]?.string))
            case "wait_process":
                steps.append(.waitProcess(match: step["match"]?.string ?? "",
                                          timeoutSeconds: Int(step["timeout_s"]?.number ?? 60)))
            default:
                throw LaunchError("launch.pre[\(i)] has unknown kind '\(kind)'")
            }
        }

        guard let targetNode = doc["launch"]?["target"] else {
            throw LaunchError("the recipe has no launch.target")
        }
        let target: Target
        switch targetNode["kind"]?.string {
        case "exe":
            let exe = try windowsPath(targetNode["exe"]?.string ?? "", field: "launch.target.exe")
            guard let host = WindowsPath.hostURL(for: exe, prefix: bottle.url),
                  FileManager.default.fileExists(atPath: host.path) else {
                throw LaunchError("launch target \(exe) does not exist in bottle \"\(bottle.name)\"")
            }
            target = .exe(windowsPath: exe,
                          arguments: targetNode["args"]?.array?.compactMap(\.string) ?? [],
                          workdir: try targetNode["workdir"]?.string.map { try windowsPath($0, field: "launch.target.workdir") })
        case "steam_app":
            guard let appID = targetNode["steam_appid"]?.number.map({ Int($0) }) else {
                throw LaunchError("launch.target has no steam_appid")
            }
            guard bottle.kind == .amphora else {
                throw LaunchError("steam_app targets are implemented for Amphora bottles only: handing arguments to CrossOver's Steam client has not been verified")
            }
            guard StoreInstaller.installedClient(.steam, in: bottle) != nil else {
                throw LaunchError("Steam is not installed in bottle \"\(bottle.name)\"; run `amphora stores install steam --bottle \"\(bottle.name)\"`")
            }
            target = .steamApp(appID: appID, arguments: targetNode["args"]?.array?.compactMap(\.string) ?? [])
        case "store_url":
            // How Windows opens such a URL is written in the prefix by the store's
            // own client: Steam registered `"…\steam.exe" -- "%1"` and Epic
            // `"…\EpicGamesLauncher.exe" %1` in this machine's bottles.
            guard let url = targetNode["url"]?.string, let scheme = url.split(separator: ":").first.map(String.init) else {
                throw LaunchError("launch.target has no url")
            }
            guard let command = WineRegistry.urlHandler(scheme: scheme, prefix: bottle.url) else {
                throw LaunchError("nothing in bottle \"\(bottle.name)\" is registered to open \(scheme):// URLs; install that store's client there first")
            }
            guard command.contains("%1") else {
                throw LaunchError("the \(scheme):// handler in \"\(bottle.name)\" takes no URL: \(command)")
            }
            target = .storeURL(url: url, arguments: WindowsCommand.split(command)
                .map { $0.replacingOccurrences(of: "%1", with: url) })
            notes.append("the command for \(scheme):// comes from the bottle's own registry; starting a game through it has not been tested on this machine")
        case let kind:
            throw LaunchError("launch.target has unknown kind '\(kind ?? "?")'")
        }

        if let open = doc["unverified"]?.array?.count, open > 0 {
            notes.append("the recipe still has \(open) unverified claim(s)")
        }

        return LaunchPlan(recipeID: id, engine: engine, bottle: bottle, game: game, preSteps: steps,
                          target: target, mainProcess: targetNode["main_process"]?.string, notes: notes)
    }

    /// Substitutes `$NAME` and `${NAME}`. Longest names first is not enough on
    /// its own (`$PROGRAM_FILES_X86` contains `$PROGRAM_FILES`), so matches are
    /// replaced by position, each spanning the full variable name.
    static func resolve(_ raw: String, variables: [String: String], field: String) throws -> String {
        let pattern = try! NSRegularExpression(pattern: #"\$(?:\{(\w+)\}|(\w+))"#)
        var out = raw
        for m in pattern.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).reversed() {
            let nameRange = Range(m.range(at: 1), in: raw) ?? Range(m.range(at: 2), in: raw)!
            let name = String(raw[nameRange])
            guard let value = variables[name], !value.isEmpty else {
                // The one a user meets is $GAME_DIR, and naming the variable
                // says nothing: it is empty exactly when the bottle holds no
                // install of the recipe's game. This resolver serves apply as
                // well as launch, so the message must not claim either.
                throw LaunchError(name == "GAME_DIR"
                    ? "$GAME_DIR is empty in \(field): this bottle holds no install of the recipe's game"
                    : "cannot resolve $\(name) in \(field)")
            }
            out.replaceSubrange(Range(m.range, in: out)!, with: value)
        }
        return out
    }
}
