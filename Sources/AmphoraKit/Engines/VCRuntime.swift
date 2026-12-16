import Foundation

/// Microsoft's Visual C++ runtime inside a bottle.
///
/// Wine carries its own `msvcp140.dll` and the rest, and loads them ahead of
/// a file on disk. So when a store installs Microsoft's redistributable -- Steam
/// does it the first time a game starts -- the registry says the runtime is
/// there, the files are there, and every program still gets Wine's. A game
/// that checks which version it was given then refuses to start: Unreal
/// Engine's launcher reads the version of the `msvcp140_2.dll` it loaded and
/// answers "The following component(s) are required to run this program:
/// Microsoft Visual C++ 2015-2022 Redistributable (x64)" (seen with Prologue:
/// Go Wayback! on Wine 11.0, 2026-12-14, with 14.52 installed beside it).
///
/// The fix is the one winetricks' `vcrun2022` makes: ask for the file on disk
/// first. Until a redistributable is installed there is no such file, Wine's
/// own copy in system32 carries Wine's mark and counts as builtin, and nothing
/// changes -- so this is written into every bottle, not only the ones that
/// turn out to need it.
public enum VCRuntime {
    /// The DLLs the 2015-2022 redistributable installs, without the MFC ones,
    /// which Wine has no copy of and so loads from disk already.
    public static let dlls = [
        "concrt140", "msvcp140", "msvcp140_1", "msvcp140_2", "msvcp140_atomic_wait", "msvcp140_codecvt_ids",
        "vcamp140", "vccorlib140", "vcomp140", "vcruntime140", "vcruntime140_1", "vcruntime140_threads",
    ]

    static let key = #"HKCU\Software\Wine\DllOverrides"#
    static let order = "native,builtin"

    /// The DLLs this bottle has no load order for yet, read from `user.reg`.
    /// One that somebody set to something else is theirs and is left alone.
    static func unset(prefix: URL) -> [String] {
        guard let text = try? String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8) else {
            return dlls
        }
        let overrides = WineRegistry.find(#"Software\Wine\DllOverrides"#, in: WineRegistry.parse(text)) ?? [:]
        let present = Set(overrides.keys.map { $0.lowercased() })
        return dlls.filter { !present.contains($0) }
    }

    /// Makes the bottle prefer an installed Microsoft runtime over Wine's own.
    /// Returns how many values were written; none once the bottle has them.
    @discardableResult
    public static func preferInstalled(prefix: URL, wine: URL, environment: [String: String],
                                       log: @Sendable (String) -> Void) throws -> Int {
        let missing = unset(prefix: prefix)
        guard !missing.isEmpty else { return 0 }
        for name in missing {
            guard let result = Shell.run(wine.path, ["reg", "add", key, "/v", name, "/t", "REG_SZ", "/d", order, "/f"],
                                         environment: environment, timeout: 60), result.status == 0 else {
                throw BottleManager.BottleError("could not write \(key)\\\(name)")
            }
        }
        log("runtime  Microsoft's Visual C++ runtime is used when a game or its store has installed it (\(missing.count) load order(s) written)")
        return missing.count
    }
}
