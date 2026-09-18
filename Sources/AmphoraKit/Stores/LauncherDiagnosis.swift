import Foundation

public struct LauncherCheck: Sendable, Equatable {
    public enum Status: String, Sendable {
        case ok, warning, missing, unknown
    }

    public let title: String
    public let status: Status
    public let detail: String
    public let fix: String?

    init(_ title: String, _ status: Status, _ detail: String, fix: String? = nil) {
        self.title = title
        self.status = status
        self.detail = detail
        self.fix = fix
    }
}

/// Reads what a store client left behind in a bottle and says where it stopped.
///
/// Every line this looks for was seen on this machine while getting the two
/// clients to run: the Epic launcher's `'NVIDIA GeForce 6800'` placeholder
/// adapter when Wine's own D3D11 could not create a device, `EOSH is disabled`
/// when its helper's installer had no .NET to run, `Failed to create persistent
/// DPoP key` on a Wine whose ncrypt cannot make ECDSA keys, and the lines that
/// replaced each of them once it was fixed (2026-09-14 and 2026-09-15).
public enum LauncherDiagnosis {
    public static func checks(for store: StoreClient, in bottle: Bottle) -> [LauncherCheck] {
        switch store.id {
        case StoreClient.epic.id: return epic(in: bottle)
        case StoreClient.steam.id: return steam(in: bottle)
        default: return [LauncherCheck("Diagnosis", .unknown, "nothing is known about \(store.displayName)")]
        }
    }

    // MARK: - Epic

    public static func epic(in bottle: Bottle) -> [LauncherCheck] {
        var checks: [LauncherCheck] = []
        guard let client = StoreInstaller.installedClient(.epic, in: bottle) else {
            return [LauncherCheck("Epic Games Launcher", .missing, "not installed in \"\(bottle.name)\"",
                                  fix: "Install it from the Stores screen.")]
        }
        checks.append(LauncherCheck("Epic Games Launcher", .ok, client))

        let mono = WineMono.isInstalled(prefix: bottle.url)
        checks.append(LauncherCheck(".NET (Wine Mono)", mono ? .ok : .missing,
                                    mono ? "installed in the bottle"
                                         : "missing, and the Epic Online Services installer runs .NET custom actions",
                                    fix: mono ? nil : "Opening the launcher from Amphora installs it from the engine's own copy."))

        let eosInstalled = EpicOnlineServices.isInstalled(prefix: bottle.url)
        var eosDetail = eosInstalled ? "installed" : "not installed"
        if let verdict = lastLine(matching: "Run completed with", in: newestEOSInstallerLog(bottle)) {
            eosDetail += "; its installer last said \(after("Run completed with", in: verdict) ?? verdict)"
        }
        checks.append(LauncherCheck("Epic Online Services", eosInstalled ? .ok : .warning, eosDetail,
                                    fix: eosInstalled ? nil : "The launcher installs it on first start once .NET is in place."))

        guard let log = newestLauncherLog(bottle), let text = try? String(contentsOf: log, encoding: .utf8) else {
            checks.append(LauncherCheck("Launcher log", .unknown, "the launcher has not run in this bottle yet"))
            checks.append(signedIn(bottle))
            return checks
        }
        // These logs are CRLF, and Swift counts "\r\n" as one character, so
        // splitting on "\n" would not split them at all.
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)

        if let adapter = lines.last(where: { $0.contains("Selected D3D11 Description:") }) {
            let name = between("Description: '", "'", in: adapter) ?? "?"
            // Wine's own D3D11 offers this placeholder when it has no real adapter.
            let placeholder = name.contains("GeForce 6800")
            checks.append(LauncherCheck("Graphics adapter", placeholder ? .missing : .ok,
                                        placeholder ? "\(name), which is what wined3d offers when it has no adapter" : name,
                                        fix: placeholder ? "Open the launcher from Amphora so it gets the engine's DXVK." : nil))
        } else if lines.contains(where: { $0.contains("Failed to create test device") || $0.contains("Failed to create device") }) {
            checks.append(LauncherCheck("Graphics adapter", .missing, "the launcher could not create a D3D11 device",
                                        fix: "Open the launcher from Amphora so it gets the engine's DXVK."))
        }

        if let dpop = lines.last(where: { $0.contains("Failed to create persistent DPoP key") }) {
            checks.append(LauncherCheck("Sign-in key (DPoP)", .missing,
                                        "the launcher could not create its key: \(after("LogDPoP: Error: ", in: dpop) ?? dpop)",
                                        fix: "Wine 11.1 added the ECDSA key type this needs; create the bottle with a newer engine."))
        } else {
            checks.append(LauncherCheck("Sign-in key (DPoP)", .ok, "no key failure in the launcher's log"))
        }

        if let failure = lines.last(where: { $0.contains("EOS Auth Login failed error:") }) {
            checks.append(LauncherCheck("Epic Online Services sign-in", .warning,
                                        after("EOS Auth Login failed error: ", in: failure) ?? failure))
        } else {
            checks.append(LauncherCheck("Epic Online Services sign-in", .ok, "no sign-in failure in the launcher's log"))
        }

        // What the launcher's own downloader last said. BuildPatchServices
        // prints a verdict per install, successful or not.
        if let verdict = lines.last(where: { $0.contains("FailureReasonText:") }) {
            let reason = after("FailureReasonText:", in: verdict) ?? verdict
            let finished = reason.contains("The operation was successful")
            checks.append(LauncherCheck("Last download", finished ? .ok : .warning,
                                        finished ? "the last one in the log finished" : reason))
        }

        // Seen in both bottles on this machine: the launcher asks Windows how
        // much room its own folder has and gets nothing back.
        if lines.contains(where: { $0.contains("Failed to retrieve disk space information") }) {
            checks.append(LauncherCheck("Disk space", .warning,
                                        "the launcher could not read the free space of its own folder, which is where an install can refuse with a space error"))
        }

        // Where an install stops before a single byte is downloaded, and the
        // one thing on this screen that no setting fixes.
        //
        // Wine's own call trace (2026-09-18): the launcher reads the
        // destination's ACL, does not find write for itself, runs its elevated
        // `prepareinstalldir` helper, which calls SetNamedSecurityInfoW, then
        // reads the ACL again and finds it unchanged -- "Authorize success
        // without gaining access" in its log. A wineserver without
        // `user.wine.sd` keeps no security descriptor for a file, so there is
        // nowhere for that entry to go. Ruled out by measurement: the folder's
        // Unix mode (0775 and 0777 both refused, before and after the helper)
        // and its location (C:\\Games\\Epic Games refused exactly like
        // C:\\Program Files).
        if let asked = lines.lastIndex(where: { $0.contains("DirectoryPreparation: Request Prepare:") }) {
            // The folder is on the line after, indented.
            let folder = lines.indices.contains(asked + 1)
                ? lines[asked + 1].trimmingCharacters(in: .whitespaces) : nil
            let alert = lines[asked...].last { $0.contains("FAlertReporter: Reporting Alert code: DP-") }
            let where_ = folder.map { " for \($0)" } ?? ""
            if let alert {
                let code = after("Reporting Alert code:", in: alert) ?? "DP"
                checks.append(LauncherCheck("Install folder", .warning,
                                            "the launcher refused the folder it was given\(where_) with \(code)",
                                            fix: "This engine's Wine keeps no file permissions of its own, so the entry the launcher grants itself is thrown away and its own check never sees it. Neither the folder nor its Unix permissions change that. Make the bottle with an engine on Wine 11.16 or newer, whose wineserver stores a file's security descriptor."))
            } else {
                checks.append(LauncherCheck("Install folder", .ok, "the last folder the launcher was given was accepted\(where_)"))
            }
        }

        if lines.contains(where: { $0.contains("[SignInRouter]") && $0.contains("Navigation Complete") }) {
            checks.append(LauncherCheck("Sign-in page", .ok, "the launcher's own sign-in page loaded"))
        }
        checks.append(signedIn(bottle))
        return checks
    }

    // MARK: - Steam

    public static func steam(in bottle: Bottle) -> [LauncherCheck] {
        var checks: [LauncherCheck] = []
        guard let client = StoreInstaller.installedClient(.steam, in: bottle) else {
            return [LauncherCheck("Steam", .missing, "not installed in \"\(bottle.name)\"",
                                  fix: "Install it from the Stores screen.")]
        }
        checks.append(LauncherCheck("Steam", .ok, client))

        // The client draws in steamwebhelper.exe, and per-app overrides do not
        // inherit, so that one needs its own.
        let registry = (try? String(contentsOf: bottle.url.appendingPathComponent("user.reg"), encoding: .utf8))
            .map(WineRegistry.parse) ?? [:]
        let helper = WineRegistry.find(#"Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides"#, in: registry)
        checks.append(LauncherCheck("Interface (DXVK)", helper?.isEmpty == false ? .ok : .warning,
                                    helper?.isEmpty == false ? "steamwebhelper.exe has its own DLL overrides"
                                                             : "steamwebhelper.exe has no overrides, and its window stays black without them",
                                    fix: helper?.isEmpty == false ? nil : "Open Steam from Amphora, which applies them."))

        let gpu = bottle.url.appendingPathComponent("drive_c/Program Files (x86)/Steam/logs/webhelper_gpu.txt")
        if let text = try? String(contentsOf: gpu, encoding: .utf8) {
            let software = text.contains("ANGLE_SWIFTSHADER")
            checks.append(LauncherCheck("Interface rendering", software ? .warning : .ok,
                                        software ? "the client's browser fell back to software rendering (ANGLE_SWIFTSHADER)"
                                                 : "the client's browser found a GPU"))
        }
        checks.append(signedIn(bottle, store: "steam"))
        return checks
    }

    // MARK: - Shared

    private static func signedIn(_ bottle: Bottle, store: String = "epic") -> LauncherCheck {
        let status = AccountScanner.scan(bottles: [bottle]).first { $0.store == store }
        switch status?.state {
        case .signedIn(let name, _):
            return LauncherCheck("Signed in", .ok, name.map { "as \($0)" } ?? "the client remembers a sign-in")
        case .notSignedIn:
            return LauncherCheck("Signed in", .warning, "no remembered sign-in in this bottle",
                                 fix: "Sign in inside the client's own window.")
        case .clientNotInstalled, .none:
            return LauncherCheck("Signed in", .unknown, "nothing to read yet")
        }
    }

    static func newestLauncherLog(_ bottle: Bottle) -> URL? {
        let users = bottle.url.appendingPathComponent("drive_c/users")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? []).filter { $0 != "Public" }
        return names.map {
            users.appendingPathComponent("\($0)/AppData/Local/EpicGamesLauncher/Saved/Logs/EpicGamesLauncher.log")
        }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func newestEOSInstallerLog(_ bottle: Bottle) -> URL? {
        let directory = bottle.url.appendingPathComponent("drive_c/ProgramData/Epic/EpicOnlineServices/EOSInstaller/Logs")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix("EOSInstaller-") }.sorted()
        return names.last.map { directory.appendingPathComponent($0) }
    }

    private static func lastLine(matching needle: String, in url: URL?) -> String? {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).last { $0.contains(needle) }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Whatever follows `needle`, with anything that looks like an account id or
    /// an address removed: these lines are quoted back to the user.
    static func after(_ needle: String, in line: String) -> String? {
        guard let range = line.range(of: needle) else { return nil }
        return masked(String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func between(_ start: String, _ end: String, in line: String) -> String? {
        guard let from = line.range(of: start), let to = line.range(of: end, range: from.upperBound..<line.endIndex) else { return nil }
        return masked(String(line[from.upperBound..<to.lowerBound]))
    }

    static func masked(_ text: String) -> String {
        var out = text
        for (pattern, replacement) in [(#"[0-9A-Fa-f]{32}"#, "<id>"),
                                       (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<address>")] {
            out = out.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return String(out.prefix(160))
    }
}
