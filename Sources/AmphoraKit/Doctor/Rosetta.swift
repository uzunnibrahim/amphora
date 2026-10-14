import Foundation

/// Every Wine engine Amphora installs is x86_64 code, so nothing Windows runs
/// without Rosetta 2. macOS updates can remove it: the update to macOS 27.0
/// (26A428) did on the development machine, and every engine then failed with
/// "Bad CPU type in executable".
public enum Rosetta {
    public static let installCommand = "softwareupdate --install-rosetta --agree-to-license"

    public struct MissingError: Error, CustomStringConvertible {
        public let description = "Rosetta 2 is not installed, and every Wine engine Amphora uses is Intel code. The Amphora app installs it by itself; from a terminal, run: \(Rosetta.installCommand)"
    }

    public struct InstallError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Whether x86_64 code actually runs, tested by starting the Intel slice of
    /// the universal /usr/bin/true. A file check alone can go stale.
    public static func canRunIntelCode() -> Bool {
        Shell.run("/usr/bin/arch", ["-x86_64", "/usr/bin/true"], timeout: 10)?.status == 0
    }

    public static func require(check: () -> Bool = canRunIntelCode) throws {
        guard check() else { throw MissingError() }
    }

    /// Installs Rosetta 2 through Software Update, accepting Apple's Rosetta
    /// license. On macOS 27.0 it finished in three seconds without asking for a
    /// password (2026-09-15), so the app offers it as a button: people who
    /// install Amphora are not asked to run anything themselves.
    public static func install(log: @Sendable (String) -> Void) throws {
        log("rosetta  \(installCommand)")
        guard let result = Shell.run("/usr/sbin/softwareupdate", ["--install-rosetta", "--agree-to-license"], timeout: 900) else {
            throw InstallError(description: "Software Update did not finish installing Rosetta 2 within 15 minutes")
        }
        guard canRunIntelCode() else {
            let tail = result.output.split(separator: "\n").suffix(3).joined(separator: " | ")
            throw InstallError(description: "Rosetta 2 still cannot run Intel code (softwareupdate exit status \(result.status)\(tail.isEmpty ? "" : ": \(tail)"))")
        }
        log("         Rosetta 2 installed")
    }
}
