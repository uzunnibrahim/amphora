import Foundation

/// Carries out a ``LaunchPlan``. With `dryRun` every step and command is
/// printed and nothing runs.
///
/// Launch never writes to a bottle: no registry key, no DLL, no file. What a
/// recipe needs in place is ``RecipeApplier``'s job, and a plan says so when a
/// bottle has not had the recipe applied.
public struct Launcher {
    public struct Options: Sendable {
        public var dryRun = false
        public var metalHUD = false
        public var cxLog: String?
        public var watchSeconds = 300
        /// Variables for this launch only, over the bottle's own.
        public var environment: [String: String] = [:]
        /// What to hand a Steam game instead of the recipe's own arguments,
        /// when whoever is playing has set their own.
        public var steamArguments: [String]?
        public init() {}
    }

    public enum Outcome: Sendable, Equatable {
        case dryRun
        case mainProcessRunning(afterSeconds: Int)
        case mainProcessNotSeen(afterSeconds: Int)
        case noMainProcessDeclared
    }

    public let plan: LaunchPlan
    public let options: Options
    public let log: @Sendable (String) -> Void

    public init(plan: LaunchPlan, options: Options, log: @escaping @Sendable (String) -> Void) {
        self.plan = plan
        self.options = options
        self.log = log
    }

    /// Arguments to CrossOver's `bin/wine` for an exe target. Every flag here is
    /// from `wine --help` on CrossOver 26.3.0; `--bottle … --no-wait -- <path>`
    /// is the form the upstream Anno 117 script uses.
    public func targetArguments() -> [String] {
        var args = ["--bottle", plan.bottle.name, "--no-gui", "--no-wait"]
        if let log = options.cxLog { args += ["--cx-log", log] }
        switch plan.target {
        case .exe(let windowsPath, let arguments, let workdir):
            if let workdir { args += ["--workdir", workdir] }
            return args + ["--", windowsPath] + arguments
        case .storeURL(_, let arguments):
            return args + ["--"] + arguments
        case .steamApp:
            // Refused for CrossOver bottles while it is unverified there.
            return []
        }
    }

    public func startArguments(_ windowsPath: String) -> [String] {
        ["--bottle", plan.bottle.name, "--no-gui", "--no-wait", "--", windowsPath]
    }

    public func run() throws -> Outcome {
        guard let wine = plan.engine.wineBinary?.path else {
            throw LaunchPlan.LaunchError("\(plan.engine.name) has no wine binary")
        }
        let dry = options.dryRun
        let id = plan.game.steamAppID.map { "appid \($0)" } ?? plan.game.epicAppName ?? ""
        log("recipe  \(plan.recipeID)\(dry ? "   (dry run: nothing will be started or stopped)" : "")")
        log("game    \(plan.game.name) [\(plan.game.store.rawValue) \(id)]")
        log("engine  \(plan.engine.name) \(plan.engine.engineVersion ?? plan.engine.bundleVersion ?? "") — \(ReportRenderer.tilde(wine))")
        switch plan.bottle.kind {
        case .crossover:
            log("bottle  \(plan.bottle.name) (CrossOver, template \(plan.bottle.template ?? "?"), graphics \(plan.bottle.graphicsBackend ?? "Auto"))")
        case .amphora:
            log("bottle  \(plan.bottle.name) (Amphora, \(plan.bottle.engineID ?? "?"))")
        }
        if options.metalHUD { log("env     MTL_HUD_ENABLED=1") }
        for note in plan.notes { log("note    \(note)") }

        let environment = launchEnvironment()
        try runPreSteps(wine: wine, environment: environment, dry: dry)

        var seen = Set(WineProcesses.list().map { $0.exeName.lowercased() })
        let started = Date()

        let arguments = try wineArguments()
        log("launch  \(plan.bottle.kind == .amphora ? "WINEPREFIX=… " : "")\(Self.display(wine, arguments))")
        if dry { return .dryRun }
        try Rosetta.require()
        if plan.bottle.kind == .crossover {
            guard let result = Shell.run(wine, arguments, environment: environment, timeout: 120) else {
                throw LaunchPlan.LaunchError("CrossOver's wine did not return within 120 s")
            }
            guard result.status == 0 else {
                let detail = result.output.split(separator: "\n").prefix(5).joined(separator: " | ")
                throw LaunchPlan.LaunchError("CrossOver's wine exited with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")")
            }
            log("        wine returned 0; watching for new Windows processes (names only, never arguments)")
        } else {
            var workdir: String?
            if case .exe(_, _, let declared) = plan.target { workdir = declared }
            try startDetached(wine: wine, arguments: arguments, environment: environment, label: "launch",
                              workdir: workdir)
        }

        return watch(started: started, seen: &seen)
    }

    // MARK: - Steps

    /// What wine is asked to run: CrossOver takes the bottle and the target on
    /// one command line, plain Wine takes the target with the prefix in its
    /// environment.
    private func wineArguments() throws -> [String] {
        if plan.bottle.kind == .crossover { return targetArguments() }
        switch plan.target {
        case .exe(let windowsPath, let arguments, _):
            return [windowsPath] + arguments
        case .storeURL(_, let arguments):
            return arguments
        case .steamApp(let appID, let arguments):
            guard let client = StoreInstaller.installedClient(.steam, in: plan.bottle) else {
                throw LaunchPlan.LaunchError("Steam is not installed in bottle \"\(plan.bottle.name)\"")
            }
            // Steam passes what follows -applaunch <appid> to the game, and a
            // second steam.exe hands the command to the client already running.
            return [client, "-applaunch", String(appID)] + (options.steamArguments ?? arguments)
        }
    }

    private func runPreSteps(wine: String, environment: [String: String], dry: Bool) throws {
        for (i, step) in plan.preSteps.enumerated() {
            let n = "pre \(i + 1)"
            switch step {
            case .killProcess(let match):
                let targets = WineProcesses.matching(match, in: WineProcesses.list())
                log("\(n)   kill_process \(match): " + (targets.isEmpty ? "none running" : targets.map { "\($0.exeName)[\($0.pid)]" }.joined(separator: ", ")))
                if !dry && !targets.isEmpty { terminate(targets) }
            case .sleep(let seconds):
                log("\(n)   sleep \(seconds) s")
                if !dry { Thread.sleep(forTimeInterval: seconds) }
            case .startExe(let path, let unless):
                if let unless, !WineProcesses.matching(unless, in: WineProcesses.list()).isEmpty {
                    log("\(n)   start_exe \(path): skipped, \(unless) is already running")
                    continue
                }
                if plan.bottle.kind == .crossover {
                    let args = startArguments(path)
                    log("\(n)   start_exe  \(Self.display(wine, args))")
                    if !dry {
                        guard let r = Shell.run(wine, args, environment: environment, timeout: 60), r.status == 0 else {
                            throw LaunchPlan.LaunchError("start_exe \(path) failed")
                        }
                    }
                } else {
                    log("\(n)   start_exe  WINEPREFIX=… \(Self.display(wine, [path]))")
                    if !dry { try startDetached(wine: wine, arguments: [path], environment: environment, label: "pre\(i + 1)") }
                }
            case .waitProcess(let match, let timeout):
                log("\(n)   wait_process \(match), up to \(timeout) s")
                if !dry {
                    let seen = poll(timeout: timeout) { !WineProcesses.matching(match, in: $0).isEmpty }
                    log("        \(match) " + (seen.map { "appeared after \($0) s" } ?? "did not appear; continuing"))
                }
            case .skipped(let kind, let reason):
                log("\(n)   \(kind) skipped: \(reason)")
            }
        }
    }

    /// CrossOver takes the bottle on the command line; an Amphora bottle is a
    /// prefix in the environment. A Steam target also gets the CEF settings the
    /// client needs -- environment only, since launch writes nothing.
    private func launchEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if plan.bottle.kind == .amphora {
            environment = BottleManager.environment(prefix: plan.bottle.url)
            if case .steamApp = plan.target {
                let os = ProcessInfo.processInfo.operatingSystemVersion
                let fixes = LauncherProfile.macOSFixes(version: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
                    .merging(LauncherProfile.forStore("steam")?.environment ?? [:]) { $1 }
                environment.merge(fixes) { $1 }
            }
        }
        if options.metalHUD { environment["MTL_HUD_ENABLED"] = "1" }
        environment.merge(options.environment) { $1 }
        // Which prefix this is does not change for one launch.
        if plan.bottle.kind == .amphora { environment["WINEPREFIX"] = plan.bottle.url.path }
        return environment
    }

    /// Starts a Windows program and returns at once, its output going to a log
    /// file in the bottle. Plain Wine has no `--no-wait`, so running it through
    /// Shell.run would block until the game exits.
    private func startDetached(wine: String, arguments: [String], environment: [String: String], label: String,
                               workdir: String? = nil) throws {
        let logs = plan.bottle.url.appendingPathComponent("amphora-logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = logs.appendingPathComponent("\(label)-\(stamp).log")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wine)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = handle
        process.standardError = handle
        // Plain Wine has no --workdir: the program starts where wine was started.
        if let workdir {
            guard let directory = WindowsPath.hostURL(for: workdir, prefix: plan.bottle.url),
                  FileManager.default.fileExists(atPath: directory.path) else {
                throw LaunchPlan.LaunchError("launch.target.workdir \(workdir) is not a folder in bottle \"\(plan.bottle.name)\"")
            }
            process.currentDirectoryURL = directory
        }
        try process.run()
        log("        started (pid \(process.processIdentifier)); Wine output → \(ReportRenderer.tilde(file.path))")
    }

    /// Watches for the game's main process, reporting every new Windows process
    /// by name. Arguments are never logged: store launchers put one-time login
    /// codes and account names there.
    private func watch(started: Date, seen: inout Set<String>) -> Outcome {
        guard let main = plan.mainProcess else { return .noMainProcessDeclared }
        while true {
            let elapsed = Int(Date().timeIntervalSince(started))
            let processes = WineProcesses.list()
            for p in processes where seen.insert(p.exeName.lowercased()).inserted {
                log(String(format: "  +%4ds  %@", elapsed, p.exeName))
            }
            if !WineProcesses.named(main, in: processes).isEmpty {
                log("main process \(main) is running, \(elapsed) s after launch")
                return .mainProcessRunning(afterSeconds: elapsed)
            }
            if elapsed >= options.watchSeconds {
                log("main process \(main) not seen within \(options.watchSeconds) s")
                return .mainProcessNotSeen(afterSeconds: elapsed)
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    // MARK: - Helpers

    private func terminate(_ processes: [WineProcess]) {
        for p in processes { _ = kill(p.pid, SIGTERM) }
        let pids = Set(processes.map(\.pid))
        let gone = poll(timeout: 5) { current in !current.contains { pids.contains($0.pid) } }
        if gone == nil {
            for p in WineProcesses.list() where pids.contains(p.pid) { _ = kill(p.pid, SIGKILL) }
        }
    }

    /// Polls the process list once a second; returns the seconds waited when
    /// the condition held, nil on timeout.
    private func poll(timeout: Int, until condition: ([WineProcess]) -> Bool) -> Int? {
        for second in 0...max(timeout, 0) {
            if condition(WineProcesses.list()) { return second }
            if second < timeout { Thread.sleep(forTimeInterval: 1) }
        }
        return nil
    }

    static func display(_ executable: String, _ args: [String]) -> String {
        ([ReportRenderer.tilde(executable)] + args).map { a in
            a.contains(" ") || a.contains("\\") || a.contains("(") ? "'\(a)'" : a
        }.joined(separator: " ")
    }
}
