import Foundation

/// Running a Windows program that did not come from a store: the setup file
/// someone downloaded, and afterwards the program it installed.
///
/// Nothing here is silent. A downloaded installer is run with its own window,
/// inside the bottle, so the person installing it sees what it asks and
/// answers it themselves.
public enum WindowsProgram {
    public struct ProgramError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// What Amphora will start. An installer is usually one of the first two;
    /// a script is not accepted, because a downloaded `.bat` is a different
    /// kind of thing to hand a prefix.
    public static let runnableExtensions = ["exe", "msi"]

    public struct Result: Sendable {
        /// Exit status, for a run that was waited on.
        public let status: Int32?
        /// Where Wine's own output went, for one that was not.
        public let logFile: URL?
    }

    /// Runs `file` in `bottle`.
    ///
    /// - Parameter wait: true for an installer, whose exit status is the answer;
    ///   false for a program, which is left running and logged to the bottle.
    @discardableResult
    public static func run(_ file: URL, in bottle: Bottle, arguments: [String] = [], wait: Bool,
                           dryRun: Bool = false,
                           log: @escaping @Sendable (String) -> Void) throws -> Result {
        guard bottle.kind == .amphora else {
            throw ProgramError("\"\(bottle.name)\" is a CrossOver bottle; Amphora runs programs in its own bottles only")
        }
        let kind = file.pathExtension.lowercased()
        guard runnableExtensions.contains(kind) else {
            throw ProgramError("\(file.lastPathComponent) is not a Windows program; Amphora runs \(runnableExtensions.map { ".\($0)" }.joined(separator: " and ")) files")
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw ProgramError("no file at \(file.path)")
        }
        let engine = try StoreInstaller.engine(for: bottle)
        let wine = engine.directory.appendingPathComponent(engine.receipt.wineBinary)
        guard FileManager.default.isExecutableFile(atPath: wine.path) else {
            throw ProgramError("\(engine.receipt.id) has no wine binary where its receipt says")
        }
        // An .msi is not a program: Windows hands it to its installer service,
        // and Wine's msiexec is the stand-in for that.
        let argv = kind == "msi" ? ["msiexec", "/i", file.path] + arguments : [file.path] + arguments

        log("program  \(file.lastPathComponent) → bottle \"\(bottle.name)\" (\(engine.receipt.id))")
        let shown = argv.map { ReportRenderer.tilde($0) }.map { $0.contains(" ") ? "'\($0)'" : $0 }
        log("run      WINEPREFIX=… \(ReportRenderer.tilde(wine.path)) \(shown.joined(separator: " "))")
        if dryRun {
            log("dry run  nothing was started")
            return Result(status: nil, logFile: nil)
        }
        try Rosetta.require()
        // Installers put shortcuts on the desktop and data in Documents; keep
        // both the bottle's own.
        try HomeIsolation.isolate(prefix: bottle.url, log: log)
        let environment = BottleManager.environment(prefix: bottle.url)
        // An installer often brings Microsoft's runtime with it; see VCRuntime.
        try VCRuntime.preferInstalled(prefix: bottle.url, wine: wine, environment: environment, log: log)

        if wait {
            log("         the installer's own window opens in the bottle; answer it there")
            guard let result = Shell.run(wine.path, argv, environment: environment, timeout: 3600) else {
                throw ProgramError("\(file.lastPathComponent) did not finish within an hour")
            }
            let wineserver = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
            _ = Shell.run(wineserver.path, ["-w"], environment: environment, timeout: 300)
            log("         finished with status \(result.status)")
            if result.status != 0 {
                let tail = result.output.split(whereSeparator: \.isNewline).suffix(4).joined(separator: " | ")
                if !tail.isEmpty { log("         \(tail)") }
            }
            return Result(status: result.status, logFile: nil)
        }

        let logs = bottle.url.appendingPathComponent("amphora-logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let logFile = logs.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-\(stamp).log")
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logFile)

        let process = Process()
        process.executableURL = wine
        process.arguments = argv
        process.environment = environment
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        log("started  \(file.lastPathComponent) (pid \(process.processIdentifier)); Wine output → \(ReportRenderer.tilde(logFile.path))")
        return Result(status: nil, logFile: logFile)
    }

    /// Windows programs inside a bottle, for picking one to start: the
    /// executables under Program Files and the bottle's own user folders, which
    /// is where an installer puts them. Windows' own directory is left out --
    /// it holds hundreds of Wine's own binaries and none of them is what
    /// someone is looking for here.
    public static func installedPrograms(in bottle: Bottle, limit: Int = 400) -> [URL] {
        let fm = FileManager.default
        let roots = ["Program Files", "Program Files (x86)", "users"]
            .map { bottle.url.appendingPathComponent("drive_c/\($0)") }
        var found: [URL] = []
        for root in roots {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker where url.pathExtension.lowercased() == "exe" {
                found.append(url)
                if found.count >= limit { return found.sorted { $0.path < $1.path } }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
