import Foundation

/// Carries out a ``LaunchPlan``. With `dryRun` every step and command is
/// printed and nothing runs.
public struct Launcher {
    public struct Options: Sendable {
        public var dryRun = false
        public var metalHUD = false
        public var cxLog: String?
        public var watchSeconds = 300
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

    /// Arguments to CrossOver's `bin/wine` for the target. Every flag here is
    /// from `wine --help` on CrossOver 26.3.0; `--bottle … --no-wait -- <path>`
    /// is the form the upstream Anno 117 script uses.
    public func targetArguments() -> [String] {
        var args = ["--bottle", plan.bottle.name, "--no-gui", "--no-wait"]
        if let log = options.cxLog { args += ["--cx-log", log] }
        if let workdir = plan.target.workdir { args += ["--workdir", workdir] }
        return args + ["--", plan.target.windowsPath] + plan.target.arguments
    }

    public func startArguments(_ windowsPath: String) -> [String] {
        ["--bottle", plan.bottle.name, "--no-gui", "--no-wait", "--", windowsPath]
    }

    public func run() throws -> Outcome {
        guard let wine = plan.engine.wineBinary?.path else {
            throw LaunchPlan.LaunchError("\(plan.engine.name) has no wine binary")
        }
        var environment = ProcessInfo.processInfo.environment
        if options.metalHUD { environment["MTL_HUD_ENABLED"] = "1" }
        let dry = options.dryRun

        let id = plan.game.steamAppID.map { "appid \($0)" } ?? plan.game.epicAppName ?? ""
        log("recipe  \(plan.recipeID)\(dry ? "   (dry run: nothing will be started or stopped)" : "")")
        log("game    \(plan.game.name) [\(plan.game.store.rawValue) \(id)]")
        log("engine  \(plan.engine.name) \(plan.engine.engineVersion ?? plan.engine.bundleVersion ?? "") — \(ReportRenderer.tilde(wine))")
        log("bottle  \(plan.bottle.name) (template \(plan.bottle.template ?? "?"), graphics \(plan.bottle.graphicsBackend ?? "Auto"))")
        if options.metalHUD { log("env     MTL_HUD_ENABLED=1") }
        for note in plan.notes { log("note    \(note)") }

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
                let args = startArguments(path)
                log("\(n)   start_exe  \(Self.display(wine, args))")
                if !dry {
                    guard let r = Shell.run(wine, args, environment: environment, timeout: 60), r.status == 0 else {
                        throw LaunchPlan.LaunchError("start_exe \(path) failed")
                    }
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

        let args = targetArguments()
        log("launch  \(Self.display(wine, args))")
        if dry { return .dryRun }
        try Rosetta.require()

        var seen = Set(WineProcesses.list().map { $0.exeName.lowercased() })
        let started = Date()
        guard let result = Shell.run(wine, args, environment: environment, timeout: 120) else {
            throw LaunchPlan.LaunchError("CrossOver's wine did not return within 120 s")
        }
        guard result.status == 0 else {
            let detail = result.output.split(separator: "\n").prefix(5).joined(separator: " | ")
            throw LaunchPlan.LaunchError("CrossOver's wine exited with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")")
        }
        log("        wine returned 0; watching for new Windows processes (names only, never arguments)")

        guard let main = plan.target.mainProcess else { return .noMainProcessDeclared }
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
