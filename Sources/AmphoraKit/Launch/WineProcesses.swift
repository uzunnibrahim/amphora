import Foundation

/// A Windows process running under Wine, as the host sees it.
public struct WineProcess: Sendable, Equatable {
    public let pid: Int32
    /// e.g. `C:\Program Files\Epic Games\RedDeadRedemption2\RDR2.exe`
    public let windowsPath: String

    /// `RDR2.exe`
    public var exeName: String {
        windowsPath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? windowsPath
    }
}

public enum WineProcesses {
    /// Wine rewrites argv[0] of every Windows process to its Windows path, so
    /// `ps` shows `C:\Program Files\…\RDR2.exe -args` (observed under CrossOver
    /// 26.3.0, with either separator). Native macOS processes never start with a
    /// drive letter, which is what keeps launch from touching them -- the Mac
    /// Epic Games Launcher.app included.
    ///
    /// Only the executable path is kept. Arguments are dropped on purpose: Epic
    /// passes a one-time login code and the account name there.
    public static func parse(psOutput: String) -> [WineProcess] {
        let line = try! NSRegularExpression(pattern: #"^\s*(\d+)\s+([A-Za-z]:[\\/].*?\.exe)(?=\s|$)"#,
                                            options: [.caseInsensitive, .anchorsMatchLines])
        let range = NSRange(psOutput.startIndex..., in: psOutput)
        return line.matches(in: psOutput, range: range).compactMap { m in
            guard let pidRange = Range(m.range(at: 1), in: psOutput),
                  let pathRange = Range(m.range(at: 2), in: psOutput),
                  let pid = Int32(psOutput[pidRange]) else { return nil }
            return WineProcess(pid: pid, windowsPath: String(psOutput[pathRange]))
        }
    }

    public static func list() -> [WineProcess] {
        guard let result = Shell.run("/bin/ps", ["-axww", "-o", "pid=,command="], timeout: 10) else { return [] }
        return parse(psOutput: result.output)
    }

    /// Case-insensitive substring of the executable name. Recipe `match`
    /// values name processes with or without `.exe` (`UbisoftGameLauncher`,
    /// `Anno117.exe`), the way the upstream Anno script's `pkill -f` did.
    public static func matching(_ match: String, in processes: [WineProcess]) -> [WineProcess] {
        processes.filter { $0.exeName.range(of: match, options: .caseInsensitive) != nil }
    }

    /// Exact executable name, case-insensitive: `RDR2.exe` must not match
    /// `PlayRDR2.exe`.
    public static func named(_ name: String, in processes: [WineProcess]) -> [WineProcess] {
        processes.filter { $0.exeName.caseInsensitiveCompare(name) == .orderedSame }
    }
}
