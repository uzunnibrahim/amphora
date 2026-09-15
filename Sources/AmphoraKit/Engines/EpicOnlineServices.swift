import Foundation

/// Epic Online Services, the helper the Epic Games Launcher signs in through.
///
/// The launcher installs it on its first start by running the installer it
/// carries, with the arguments below (its EOSInstaller log, 2026-09-14). That
/// MSI needs .NET (``WineMono``). After it failed once, the launcher did not try
/// again by itself: every start showed "Epic Online Services is not installed"
/// with a Restart button. Amphora runs the same installer before opening the
/// launcher instead; with Wine Mono in place it finished in 22 seconds
/// (2026-09-15, Whisky Wine 3.1.1).
///
/// A bottle where the launcher has never run has no installer to run: the
/// launcher's own MSI leaves only InstallChainer.exe and the DTF library in
/// Extras/EOS, and fetches EpicOnlineServicesInstaller.exe (257 MB) itself on
/// first start (2026-09-15). What matters there is that .NET is already in
/// place, so the launcher's own attempt succeeds.
public enum EpicOnlineServices {
    public struct EOSError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Present after that successful install.
    static let host = #"C:\Program Files (x86)\Epic Games\Epic Online Services\service\EpicOnlineServicesHost.exe"#
    /// Beside the launcher, in either Program Files folder the launcher can use.
    static let installers = [
        #"C:\Program Files\Epic Games\Launcher\Portal\Extras\EOS\EpicOnlineServicesInstaller.exe"#,
        #"C:\Program Files (x86)\Epic Games\Launcher\Portal\Extras\EOS\EpicOnlineServicesInstaller.exe"#,
    ]
    static let arguments = ["/upgrade", "productid=EpicGamesLauncher", "minversion=5.3.0", "/quiet"]

    public static func isInstalled(prefix: URL) -> Bool {
        WindowsPath.hostURL(for: host, prefix: prefix).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Runs the launcher's own EOS installer when EOS is missing. Returns false,
    /// running nothing, when the launcher carries no installer.
    @discardableResult
    public static func ensureInstalled(prefix: URL, wine: URL, log: @Sendable (String) -> Void) throws -> Bool {
        if isInstalled(prefix: prefix) { return true }
        let fm = FileManager.default
        guard let installer = installers.compactMap({ WindowsPath.hostURL(for: $0, prefix: prefix) })
            .first(where: { fm.fileExists(atPath: $0.path) }) else {
            log("note     Epic Online Services is not installed yet; the launcher downloads its installer on first start, and .NET is ready for it")
            return false
        }
        log("EOS      installing Epic Online Services with the launcher's own installer (about half a minute)")
        guard let run = Shell.run(wine.path, [installer.path] + arguments,
                                  environment: BottleManager.environment(prefix: prefix), timeout: 900) else {
            throw EOSError("the Epic Online Services installer did not finish within 15 minutes")
        }
        guard isInstalled(prefix: prefix) else {
            throw EOSError(#"the Epic Online Services installer exited with status \#(run.status) but left no EpicOnlineServicesHost.exe; its logs are in C:\ProgramData\Epic\EpicOnlineServices\EOSInstaller\Logs"#)
        }
        log("         Epic Online Services installed")
        return true
    }
}
