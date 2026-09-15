import Foundation

/// Wine Mono, Wine's .NET runtime, taken from the copy the engine ships.
///
/// Bottles are created with mscoree disabled so wineboot cannot stop on Wine's
/// "download Wine Mono" dialog. Without a runtime, installers with .NET custom
/// actions fail: the Epic Online Services MSI hit "SFXCA: Failed to get
/// requested CLR info" on every one and rolled back with 1603 (2026-09-14), so
/// the Epic launcher asked for EOS on every start. Registering mscoree runs
/// Wine's install_wine_mono, which finds share/wine/mono/wine-mono-<version>
/// beside the engine and installs only its support package, with no dialog:
/// five seconds on Whisky Wine 3.1.1, after which the same EOS installer
/// succeeded (2026-09-15).
public enum WineMono {
    public struct MonoError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Wine Mono's upgrade code `{DE624609-C6B5-486A-9274-EF0B854F6BC5}`, the one
    /// mscoree looks up, in the packed form Windows Installer writes.
    static let packedUpgradeCode = "906426ED5B6CA6842947FEB058F4B65C"

    /// The runtime folder the engine's mscoree will use, if the engine ships it.
    /// mscoree accepts only its own version (`wine-mono-10.4.1` in Wine 11.0,
    /// `wine-mono-11.3.0` in Wine 11.17) and otherwise falls back to the download
    /// dialog, so any other folder counts as no runtime.
    public static func bundledRuntime(wineBinary: URL) -> URL? {
        let wineRoot = wineBinary.deletingLastPathComponent().deletingLastPathComponent()
        guard let expected = expectedRuntimeName(mscoree: wineRoot.appendingPathComponent("lib/wine/x86_64-windows/mscoree.dll"))
        else { return nil }
        let runtime = wineRoot.appendingPathComponent("share/wine/mono").appendingPathComponent(expected)
        let supportPackage = runtime.appendingPathComponent("support/winemono-support.msi")
        return FileManager.default.fileExists(atPath: supportPackage.path) ? runtime : nil
    }

    /// `wine-mono-<version>` as compiled into mscoree.dll, where it is UTF-16.
    static func expectedRuntimeName(mscoree: URL) -> String? {
        guard let data = try? Data(contentsOf: mscoree) else { return nil }
        let marker = Data("wine-mono-".utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })
        guard let found = data.range(of: marker) else { return nil }
        var version = ""
        var i = found.upperBound
        while i + 1 < data.endIndex, data[i + 1] == 0,
              data[i] == UInt8(ascii: ".") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(data[i]) {
            version.append(Character(Unicode.Scalar(data[i])))
            i += 2
        }
        while version.hasSuffix(".") { version.removeLast() }
        return version.isEmpty ? nil : "wine-mono-" + version
    }

    /// Whether the support package is registered, read from system.reg.
    /// wineserver writes that file out with a delay, so a fresh install can read
    /// as missing; installing again costs a few seconds, because
    /// install_wine_mono returns at once when the package is there.
    public static func isInstalled(prefix: URL) -> Bool {
        guard let data = try? Data(contentsOf: prefix.appendingPathComponent("system.reg")) else { return false }
        return data.range(of: Data((#"Installer\\UpgradeCodes\\"# + packedUpgradeCode).utf8)) != nil
    }

    /// Installs the support package from the engine's runtime when it is missing.
    /// Returns false, running nothing, when the engine ships no runtime its
    /// mscoree accepts.
    @discardableResult
    public static func ensureInstalled(prefix: URL, wine: URL, log: @Sendable (String) -> Void) throws -> Bool {
        if isInstalled(prefix: prefix) { return true }
        guard let runtime = bundledRuntime(wineBinary: wine) else { return false }
        log(".NET     installing Wine Mono's support package from the engine's \(runtime.lastPathComponent)")
        let env = BottleManager.environment(prefix: prefix)
        guard let run = Shell.run(wine.path, ["regsvr32", "/s", "mscoree.dll"], environment: env, timeout: 300) else {
            throw MonoError("registering mscoree.dll did not finish within 5 minutes")
        }
        let key = #"HKLM\Software\Microsoft\Windows\CurrentVersion\Installer\UpgradeCodes\"# + packedUpgradeCode
        guard Shell.run(wine.path, ["reg", "query", key], environment: env, timeout: 60)?.status == 0 else {
            throw MonoError("Wine Mono's support package is not registered after regsvr32 (exit status \(run.status))")
        }
        log("         Wine Mono ready")
        return true
    }
}
