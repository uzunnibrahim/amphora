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

    public struct Target: Sendable, Equatable {
        public let windowsPath: String
        public let arguments: [String]
        public let workdir: String?
        public let mainProcess: String?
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
    /// Worth saying, not worth stopping for.
    public let notes: [String]

    public static func make(recipe doc: JSONValue, engines: [EngineInstall], bottles: [Bottle],
                            system: SystemInfo, bottleName: String? = nil) throws -> LaunchPlan {
        let id = doc["id"]?.string ?? "?"
        let requires = doc["requires"]
        var notes: [String] = []

        let backend = requires?["engine"]?["backend"]?.string ?? "?"
        guard backend == "crossover" else {
            throw LaunchError("launch supports the crossover backend only so far; '\(backend)' is not implemented")
        }
        guard let engine = engines.first(where: { $0.backend == backend && $0.wineBinary != nil }) else {
            throw LaunchError("no CrossOver install with a wine binary was found in /Applications")
        }
        for (key, wrongOrder, word) in [("min_version", ComparisonResult.orderedAscending, "at least"), ("max_version", .orderedDescending, "at most")] {
            guard let bound = requires?["engine"]?[key]?.string, bound != "UNVERIFIED" else { continue }
            guard let version = engine.engineVersion else {
                notes.append("engine version unknown, so the recipe's \(word) \(bound) could not be checked")
                continue
            }
            if Version.compare(version, bound) == wrongOrder {
                throw LaunchError("\(engine.name) \(version) is outside the recipe's range: it needs \(word) \(bound)")
            }
        }

        let stores = doc["game"]?["stores"]?.array ?? []
        let appids = Set(stores.compactMap { $0["steam_appid"]?.number.map { Int($0) } })
        let epicNames = Set(stores.compactMap { $0["epic_app_name"]?.string })
        let candidates: [(Bottle, InstalledGame)] = bottles
            .filter { bottleName == nil || $0.name == bottleName }
            .flatMap { b in
                b.games.filter { g in
                    (g.steamAppID.map(appids.contains) ?? false) || (g.epicAppName.map(epicNames.contains) ?? false)
                }.map { (b, $0) }
            }
        guard !candidates.isEmpty else {
            throw LaunchError(bottleName.map { "the game is not installed in bottle \"\($0)\"" } ?? "the game is not installed in any CrossOver bottle")
        }
        guard candidates.count == 1 else {
            let names = candidates.map { "\"\($0.0.name)\"" }.joined(separator: ", ")
            throw LaunchError("the game is installed in several bottles (\(names)); pass --bottle")
        }
        let (bottle, game) = candidates[0]
        if game.downloadIncomplete {
            throw LaunchError("\(game.name) has not finished downloading in bottle \"\(bottle.name)\"")
        }

        let stackValue = requires?["graphics"]?["stack"]
        let stacks = stackValue?.array?.compactMap(\.string) ?? [stackValue?.string].compactMap { $0 }
        if let forced = bottle.graphicsBackend {
            guard stacks.contains(forced) else {
                throw LaunchError("bottle \"\(bottle.name)\" forces the \(forced) graphics backend but the recipe needs \(stacks.joined(separator: " or ")). Launch does not change bottles; set CX_GRAPHICS_BACKEND in its [EnvironmentVariables] or in CrossOver's bottle settings.")
            }
        } else {
            notes.append("bottle \"\(bottle.name)\" leaves the graphics backend on Auto; the recipe needs \(stacks.joined(separator: " or ")), and Auto was observed choosing d3dmetal on CrossOver 26.3.0")
        }
        let available = stacks.filter { s in engine.graphics.contains { $0.stack == s && $0.present == true } }
        guard !available.isEmpty else {
            throw LaunchError("\(engine.name) does not carry \(stacks.joined(separator: " or "))")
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
                let c = try? Condition(text)
                switch c?.evaluate(in: context) {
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

        guard let target = doc["launch"]?["target"] else {
            throw LaunchError("the recipe has no launch.target")
        }
        guard target["kind"]?.string == "exe" else {
            throw LaunchError("store_url targets are not implemented yet: there is no verified way to hand a URL to a store client inside a bottle")
        }
        let exe = try windowsPath(target["exe"]?.string ?? "", field: "launch.target.exe")
        guard let host = WindowsPath.hostURL(for: exe, prefix: bottle.url),
              FileManager.default.fileExists(atPath: host.path) else {
            throw LaunchError("launch target \(exe) does not exist in bottle \"\(bottle.name)\"")
        }
        let workdir = try target["workdir"]?.string.map { try windowsPath($0, field: "launch.target.workdir") }

        if let open = doc["unverified"]?.array?.count, open > 0 {
            notes.append("the recipe still has \(open) unverified claim(s)")
        }

        return LaunchPlan(
            recipeID: id, engine: engine, bottle: bottle, game: game, preSteps: steps,
            target: Target(windowsPath: exe, arguments: target["args"]?.array?.compactMap(\.string) ?? [],
                           workdir: workdir, mainProcess: target["main_process"]?.string),
            notes: notes
        )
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
                throw LaunchError("cannot resolve $\(name) in \(field) for launch")
            }
            out.replaceSubrange(Range(m.range, in: out)!, with: value)
        }
        return out
    }
}
