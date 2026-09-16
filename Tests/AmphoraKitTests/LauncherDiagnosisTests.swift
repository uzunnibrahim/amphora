import Foundation
import Testing
@testable import AmphoraKit

@Suite("Launcher diagnosis")
struct LauncherDiagnosisTests {
    private let fm = FileManager.default

    /// A bottle with the Epic launcher installed and whatever logs a test needs.
    /// The logs are written with CRLF, like the real ones.
    private func bottle(launcherLog: String? = nil, installerLog: String? = nil,
                        eosInstalled: Bool = false, monoInstalled: Bool = false) throws -> (root: URL, bottle: Bottle) {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-diagnose-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("Epic")
        let launcher = prefix.appendingPathComponent("drive_c/Program Files/Epic Games/Launcher/Portal/Binaries/Win64")
        try fm.createDirectory(at: launcher, withIntermediateDirectories: true)
        fm.createFile(atPath: launcher.appendingPathComponent("EpicGamesLauncher.exe").path, contents: Data())
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")

        func write(_ text: String, to url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: url)
        }
        if let launcherLog {
            try write(launcherLog, to: prefix.appendingPathComponent(
                "drive_c/users/crossover/AppData/Local/EpicGamesLauncher/Saved/Logs/EpicGamesLauncher.log"))
        }
        if let installerLog {
            try write(installerLog, to: prefix.appendingPathComponent(
                "drive_c/ProgramData/Epic/EpicOnlineServices/EOSInstaller/Logs/EOSInstaller-2026.09.15-09.08.48.log"))
        }
        if monoInstalled {
            try Data(#"[Software\\Microsoft\\Windows\\CurrentVersion\\Installer\\UpgradeCodes\\906426ED5B6CA6842947FEB058F4B65C] 1"#.utf8)
                .write(to: prefix.appendingPathComponent("system.reg"))
        }
        if eosInstalled {
            let service = prefix.appendingPathComponent("drive_c/Program Files (x86)/Epic Games/Epic Online Services/service")
            try fm.createDirectory(at: service, withIntermediateDirectories: true)
            fm.createFile(atPath: service.appendingPathComponent("EpicOnlineServicesHost.exe").path, contents: Data())
        }
        let made = Bottle(name: "Epic", url: prefix, template: nil, version: nil, wineArch: nil,
                          environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")
        return (root, made)
    }

    private func check(_ checks: [LauncherCheck], _ title: String) throws -> LauncherCheck {
        try #require(checks.first { $0.title == title })
    }

    /// The bottle as it was before the two fixes: Wine's own D3D11 with no
    /// adapter, and an ncrypt that cannot make the launcher's sign-in key.
    @Test func namesWhatStoppedTheLauncher() throws {
        let log = """
        LogStandaloneRenderer: Testing D3D11 adapter: 0. Description: 'NVIDIA GeForce 6800'. VendorId: 10de.
        LogStandaloneRenderer: Selected D3D11 Description: 'NVIDIA GeForce 6800'. VendorId: 10de.
        LogDPoP: Error: Failed to create persistent DPoP key (Status: 0x80090029)
        LogEOSManagerEGL: Error: EOS Auth Login failed error: EOS_NotConfigured
        LogEOSManagerEGLCallback: [EOS SDK: NotLoggedIn] LogEOS: nothing else matters here
        """
        let made = try bottle(launcherLog: log,
                              installerLog: "FApplication: Run completed with MsiErrorInstallFailure (1603)\nFApplication: Cleaned \"C:\\ProgramData\\Epic\" system:0")
        defer { try? fm.removeItem(at: made.root) }
        let checks = LauncherDiagnosis.epic(in: made.bottle)

        #expect(try check(checks, "Graphics adapter").status == .missing)
        #expect(try check(checks, "Sign-in key (DPoP)").status == .missing)
        #expect(try check(checks, "Epic Online Services sign-in").detail == "EOS_NotConfigured")
        let eos = try check(checks, "Epic Online Services")
        #expect(eos.status == .warning)
        #expect(eos.detail.contains("MsiErrorInstallFailure (1603)"))
        // The logs are CRLF, which Swift counts as one character: a quote that
        // swallowed the next line would mean the file was never split.
        #expect(!eos.detail.contains("Cleaned"))
        #expect(try !check(checks, "Sign-in key (DPoP)").detail.contains("EOS Auth"))
    }

    /// The same bottle after them, which is where the Epic Beta bottle stands.
    @Test func saysWhenOnlyTheSignInIsLeft() throws {
        let log = """
        LogStandaloneRenderer: Selected D3D11 Description: 'Apple M4 Pro'. VendorId: 106b.
        [SignInRouter] GoToUrl('/id/login?loginId=5cf5b37d')
        [SignInRouter]    Navigation Complete.
        LogInit: AllCheckComplete SelfUpdate=1 SignedIn=0 RequiresRestart=0
        """
        let made = try bottle(launcherLog: log,
                              installerLog: "FApplication: Run completed with Success (0)",
                              eosInstalled: true, monoInstalled: true)
        defer { try? fm.removeItem(at: made.root) }
        let checks = LauncherDiagnosis.epic(in: made.bottle)

        #expect(try check(checks, "Graphics adapter").detail == "Apple M4 Pro")
        #expect(try check(checks, "Epic Online Services").status == .ok)
        #expect(try check(checks, "Sign-in key (DPoP)").status == .ok)
        #expect(try check(checks, "Sign-in page").status == .ok)
        #expect(try check(checks, "Signed in").status == .warning, "nobody has signed in yet")
        #expect(!checks.contains { $0.status == .missing })
    }

    /// The launcher's own downloader writes a verdict per install, and the
    /// bottle here has a finished one followed by nothing else. The successful
    /// wording is the one seen on this machine; a failure is anything else,
    /// which is why the check reads the last verdict rather than hunting for a
    /// failure that an install after it may already have replaced.
    @Test func readsTheLastDownloadVerdictAndTheDiskSpaceWarning() throws {
        let finished = """
        LogStandaloneRenderer: Selected D3D11 Description: 'Apple M4 Pro'. VendorId: 106b.
        LogPortal: Warning: Failed to retrieve disk space information for path: C:/Program Files/Epic Games/
        LogBuildPatchServices: Build Stat: FailureReasonText: There is not enough space on the disk.
        LogBuildPatchServices: Build Stat: FailureReasonText: The operation was successful.
        """
        let ok = try bottle(launcherLog: finished, eosInstalled: true, monoInstalled: true)
        defer { try? fm.removeItem(at: ok.root) }
        let after = LauncherDiagnosis.epic(in: ok.bottle)
        #expect(try check(after, "Last download").status == .ok)
        #expect(try check(after, "Disk space").status == .warning)

        // The same two, the other way round: the install that failed is the
        // one the user is looking at.
        let failed = try bottle(launcherLog: """
        LogBuildPatchServices: Build Stat: FailureReasonText: The operation was successful.
        LogBuildPatchServices: Build Stat: FailureReasonText: There is not enough space on the disk.
        """, eosInstalled: true, monoInstalled: true)
        defer { try? fm.removeItem(at: failed.root) }
        let checks = LauncherDiagnosis.epic(in: failed.bottle)
        let download = try check(checks, "Last download")
        #expect(download.status == .warning)
        #expect(download.detail == "There is not enough space on the disk.")
        #expect(!checks.contains { $0.title == "Disk space" }, "nothing in this log says so")
    }

    /// What the RDR2 install did on this machine on 2026-09-16: the commandlet
    /// that prepares the folder returned ok, the launcher decided it had not
    /// gained access anyway, and the user saw DP-07 instead of a download.
    @Test func namesTheFolderAnInstallWasRefusedFor() throws {
        let refused = try bottle(launcherLog: """
        DirectoryPreparation: Request Prepare:
        \tC:/Program Files/Epic Games/RedDeadRedemption2
        DirectoryPreparation: Process Result: ok
        DirectoryPreparation: Authorize success without gaining access
        LogPortal: Error: FAlertReporter: Reporting Alert code: DP-07
        """, eosInstalled: true, monoInstalled: true)
        defer { try? fm.removeItem(at: refused.root) }
        let folder = try check(LauncherDiagnosis.epic(in: refused.bottle), "Install folder")
        #expect(folder.status == .warning)
        #expect(folder.detail.contains("C:/Program Files/Epic Games/RedDeadRedemption2"))
        #expect(folder.detail.contains("DP-07"))

        // An alert from an earlier install is not this one's.
        let accepted = try bottle(launcherLog: """
        LogPortal: Error: FAlertReporter: Reporting Alert code: DP-07
        DirectoryPreparation: Request Prepare:
        \tC:/users/crossover/Games/RedDeadRedemption2
        DirectoryPreparation: Process Result: ok
        """, eosInstalled: true, monoInstalled: true)
        defer { try? fm.removeItem(at: accepted.root) }
        let second = try check(LauncherDiagnosis.epic(in: accepted.bottle), "Install folder")
        #expect(second.status == .ok)
        #expect(second.detail.contains("C:/users/crossover/Games/RedDeadRedemption2"))
    }

    @Test func aBottleWithoutTheClientSaysOnlyThat() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-diagnose-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let empty = Bottle(name: "Empty", url: root, template: nil, version: nil, wineArch: nil,
                           environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")
        let checks = LauncherDiagnosis.epic(in: empty)
        #expect(checks.count == 1)
        #expect(checks[0].status == .missing)
    }
}
