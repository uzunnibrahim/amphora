import Foundation

/// What a store client needs to draw its window under Wine on macOS.
///
/// The values are facts read from frankea/Whisky's launcher presets and macOS
/// compatibility fixes on 2026-09-14, not copied code. Whisky's backend
/// resolver sends every launcher to DXVK because "the CEF gpu process fails to
/// create its window swapchain and the client shows no window (or a black
/// one)" -- what the Steam client did on Wine Staging 11.17 here.
public struct LauncherProfile: Sendable, Equatable {
    public let storeID: String
    /// The client and every helper that draws its UI. Per-app DLL overrides do
    /// not inherit, and Steam draws in steamwebhelper.exe, so an entry on
    /// steam.exe alone leaves the window blank.
    public let executables: [String]
    /// Helpers get nvapi64 disabled: Chromium probes for an NVIDIA GPU, and an
    /// answer makes it load D3DMetal and take the helper down.
    public let helpers: [String]
    public let environment: [String: String]

    public static func forStore(_ id: String) -> LauncherProfile? {
        switch id {
        case "steam":
            return LauncherProfile(
                storeID: id,
                executables: ["steam.exe", "steamwebhelper.exe", "steamservice.exe"],
                helpers: ["steamwebhelper.exe", "steamservice.exe"],
                environment: [
                    "LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "LC_TIME": "C", "LC_NUMERIC": "C",
                    "STEAM_DISABLE_CEF_SANDBOX": "1", "STEAM_RUNTIME": "0", "DXVK_ASYNC": "1",
                ])
        case "epic":
            return LauncherProfile(
                storeID: id,
                executables: ["EpicGamesLauncher.exe", "EpicWebHelper.exe"],
                helpers: ["EpicWebHelper.exe"],
                environment: ["LC_ALL": "en_US.UTF-8", "D3DM_FORCE_D3D11": "1", "WINE_DISABLE_NTDLL_THREAD_REGS": "1"])
        default:
            return nil
        }
    }

    /// A game executable: DXVK overrides only. No helpers, so nvapi64 stays
    /// enabled -- games ask it about the GPU -- and no launcher environment.
    public static func game(executables: [String]) -> LauncherProfile {
        LauncherProfile(storeID: "game", executables: executables, helpers: [], environment: [:])
    }

    /// Whisky's universal and macOS-version-gated fixes. The CEF sandbox cannot
    /// work under Wine; without disabling it launchers crash or hang.
    public static func macOSFixes(version: String) -> [String: String] {
        var env = ["STEAM_DISABLE_CEF_SANDBOX": "1", "CEF_DISABLE_SANDBOX": "1"]
        if Version.compare(version, "15.3") != .orderedAscending {
            env["MTL_DEBUG_LAYER"] = "0"
            env["D3DM_VALIDATION"] = "0"
            env["WINE_DISABLE_NTDLL_THREAD_REGS"] = "1"
        }
        if Version.compare(version, "15.4") != .orderedAscending {
            env["WINEFSYNC"] = "0"
            env["WINE_ENABLE_PIPE_SYNC_FOR_APP"] = "0"
            env["STEAM_RUNTIME"] = "0"
            // Whisky applies 8:8 on every 15.4+ Mac regardless of core count.
            env["WINE_CPU_TOPOLOGY"] = "8:8"
            env["WINE_THREAD_PRIORITY_PRESERVE"] = "1"
            env["WINE_ENABLE_POSIX_SIGNALS"] = "1"
            env["WINE_SIGPIPE_IGNORE"] = "1"
            env["WINE_PRELOADER_DEBUG"] = "0"
            env["WINE_DISABLE_FAST_PATH"] = "1"
        }
        if Version.compare(version, "15.4.1") != .orderedAscending {
            env["WINE_MACH_PORT_TIMEOUT"] = "30000"
            env["WINE_MACH_PORT_RETRY_COUNT"] = "5"
        }
        // Whisky also has a 15.4+ case that depends on the existing environment;
        // it was not read, so it is not reproduced here.
        return env
    }
}

public enum GraphicsLayers {
    public struct LayerError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Whisky's DXVK preset: native-then-builtin for the D3D DLLs, d3d12 off so a
    /// DX12 probe cannot take DXVK's adapter into a different D3D12 layer.
    public static let dxvkOverrides: [(dll: String, mode: String)] = [
        ("dxgi", "native,builtin"), ("d3d9", "native,builtin"), ("d3d10core", "native,builtin"),
        ("d3d11", "native,builtin"), ("d3d12", ""),
    ]

    /// The DXVK payload an engine ships, if any. Whisky Wine keeps it in
    /// Libraries/DXVK/{x64,x32}; Gcenx builds have none.
    public static func dxvkPayload(engineDirectory: URL) -> URL? {
        let dir = engineDirectory.appendingPathComponent("Libraries/DXVK")
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("x64/d3d11.dll").path) ? dir : nil
    }

    /// True for a native PE: winebuild stamps "Wine builtin DLL" into the 16 bytes
    /// at 0x40 of its fake DLLs. Too short to tell counts as not native.
    static func isNativePE(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: 0x40)) != nil,
              let marker = try? handle.read(upToCount: 16), marker.count == 16 else { return false }
        return marker != Data("Wine builtin DLL".utf8)
    }

    /// Registry writes for a profile, as (key, value name, data).
    static func registryWrites(for profile: LauncherProfile) -> [(key: String, name: String, data: String)] {
        profile.executables.flatMap { exe -> [(key: String, name: String, data: String)] in
            let key = #"HKCU\Software\Wine\AppDefaults\"# + exe + #"\DllOverrides"#
            var writes = dxvkOverrides.map { (key: key, name: $0.dll, data: $0.mode) }
            if profile.helpers.contains(exe) { writes.append((key: key, name: "nvapi64", data: "")) }
            return writes
        }
    }

    /// Puts DXVK into the prefix the way Whisky does for launchers and writes the
    /// per-app overrides. Every overwritten or removed file is kept under
    /// amphora-backup/, so the change can be undone by hand. Returns that folder,
    /// or nil when nothing had to be moved.
    @discardableResult
    public static func deployDXVK(payload: URL, prefix: URL, profile: LauncherProfile,
                                  regAdd: (_ key: String, _ name: String, _ data: String) throws -> Void,
                                  log: @Sendable (String) -> Void) throws -> URL? {
        let placement = try placeDXVK(payload: payload, prefix: prefix, log: log)
        let writes = registryWrites(for: profile)
        for w in writes { try regAdd(w.key, w.name, w.data) }
        log("graphics DXVK for \(profile.storeID): \(placement.placed) DLL(s) placed, \(writes.count) override(s) on \(profile.executables.joined(separator: ", "))")
        if let backup = placement.backup { log("         originals kept in \(ReportRenderer.tilde(backup.path))") }
        return placement.backup
    }

    /// The file half of a DXVK deploy: the engine's DLLs into the prefix, with
    /// whatever they replace kept under amphora-backup/. Overrides are written
    /// separately, because a recipe brings its own set.
    @discardableResult
    public static func placeDXVK(payload: URL, prefix: URL,
                                 log: @Sendable (String) -> Void) throws -> (placed: Int, backup: URL?) {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        // Unique per call: two deploys inside one second must not share a folder.
        let backup = prefix.appendingPathComponent("amphora-backup/dxvk-\(stamp)-\(UUID().uuidString.prefix(8))")
        var changed = 0
        var backedUp = false

        for (arch, systemDir) in [("x64", "system32"), ("x32", "syswow64")] {
            let target = prefix.appendingPathComponent("drive_c/windows/\(systemDir)")
            let source = payload.appendingPathComponent(arch)
            guard fm.fileExists(atPath: target.path),
                  let dlls = try? fm.contentsOfDirectory(atPath: source.path).filter({ $0.lowercased().hasSuffix(".dll") }) else { continue }
            for dll in dlls.sorted() {
                let from = source.appendingPathComponent(dll)
                let to = target.appendingPathComponent(dll)
                if fm.contentsEqual(atPath: from.path, andPath: to.path) { continue }
                if fm.fileExists(atPath: to.path) {
                    try fm.createDirectory(at: backup.appendingPathComponent(systemDir), withIntermediateDirectories: true)
                    try fm.moveItem(at: to, to: backup.appendingPathComponent("\(systemDir)/\(dll)"))
                    backedUp = true
                }
                try fm.copyItem(at: from, to: to)
                changed += 1
            }
            // DXVK-macOS ships no dxgi. A native one left by a DXMT deploy would
            // pair with DXVK's d3d11 and fail swapchain creation, so it moves aside
            // and Wine's builtin answers the ",b" half of the override.
            let dxgi = target.appendingPathComponent("dxgi.dll")
            if !fm.fileExists(atPath: source.appendingPathComponent("dxgi.dll").path),
               fm.fileExists(atPath: dxgi.path), isNativePE(dxgi) {
                try fm.createDirectory(at: backup.appendingPathComponent(systemDir), withIntermediateDirectories: true)
                try fm.moveItem(at: dxgi, to: backup.appendingPathComponent("\(systemDir)/dxgi.dll"))
                backedUp = true
                log("         moved a stale native \(systemDir)/dxgi.dll aside")
            }
        }

        return (changed, backedUp ? backup : nil)
    }
}
