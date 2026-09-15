import Foundation

/// Every Wine engine Amphora installs is x86_64 code, so nothing Windows runs
/// without Rosetta 2. macOS updates can remove it: the update to macOS 27.0
/// (26A428) did on the development machine, and every engine then failed with
/// "Bad CPU type in executable".
public enum Rosetta {
    public static let installCommand = "softwareupdate --install-rosetta --agree-to-license"

    public struct MissingError: Error, CustomStringConvertible {
        public let description = "Rosetta 2 is not installed, and every Wine engine Amphora uses is Intel code. Install it with: \(Rosetta.installCommand)"
    }

    /// Whether x86_64 code actually runs, tested by starting the Intel slice of
    /// the universal /usr/bin/true. A file check alone can go stale.
    public static func canRunIntelCode() -> Bool {
        Shell.run("/usr/bin/arch", ["-x86_64", "/usr/bin/true"], timeout: 10)?.status == 0
    }

    public static func require(check: () -> Bool = canRunIntelCode) throws {
        guard check() else { throw MissingError() }
    }
}
