import Foundation

/// A Wine build Amphora may download.
public struct EngineRelease: Sendable, Equatable {
    /// The value recipes use in `requires.engine.backend`.
    public let backend: String
    public let version: String
    public let url: URL
    public let sha256: String
    public let size: Int64

    public var id: String { "\(backend)-\(version)" }
}

public enum EngineCatalog {
    /// Pinned from GitHub release API asset digests, read 2026-09-14: Gcenx/macOS_Wine_builds
    /// 11.17 (published 2026-09-11) and frankea/Whisky v3.1.1 (published 2026-06-13).
    ///
    /// Only LGPL Wine builds belong here. Gcenx/game-porting-toolkit is absent on
    /// purpose: its release notes say the archive contains Apple's D3DMetal under
    /// Apple's license, and Amphora does not distribute D3DMetal.
    public static let pinned: [EngineRelease] = [
        EngineRelease(
            backend: "wine-staging", version: "11.17",
            url: URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.17/wine-staging-11.17-osx64.tar.xz")!,
            sha256: "aff31fb4ce1a2d769d7c4525664331cad70a8c3a92b587a374f82517532069e2",
            size: 193_354_896),
        EngineRelease(
            backend: "wine-devel", version: "11.17",
            url: URL(string: "https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.17/wine-devel-11.17-osx64.tar.xz")!,
            sha256: "c2b3a8274dbc594deaa64e40469b607cbc4aa8ef5656dec4c5f6f3dac0da770c",
            size: 191_290_556),
        // frankea/Whisky v3.1.1 Libraries.tar.gz, digest from the GitHub release API,
        // re-hashed after download on 2026-09-14. Contents verified: Wine 11.0 with
        // DXMT 0.80 built in, DXVK-macOS 1.10.3, MoltenVK, Wine Mono and Gecko, and no
        // Apple D3DMetal. Unlike the Gcenx builds, its winemac.so exports
        // macdrv_functions, which DXMT needs to create a window.
        EngineRelease(
            backend: "whiskywine", version: "3.1.1",
            url: URL(string: "https://github.com/frankea/Whisky/releases/download/v3.1.1/Libraries.tar.gz")!,
            sha256: "01f3a1b43b98065fe20c529c1023b61dd79a6d2ad93bba6040865f646481ccf3",
            size: 332_438_526),
    ]

    /// `wine-staging` (newest pinned) or `wine-staging@11.17`.
    public static func release(for spec: String) -> EngineRelease? {
        let parts = spec.split(separator: "@", maxSplits: 1).map(String.init)
        let candidates = pinned.filter { $0.backend == parts[0] }
        if parts.count == 2 { return candidates.first { $0.version == parts[1] } }
        return candidates.max { Version.compare($0.version, $1.version) == .orderedAscending }
    }

    public static let gptkGuidance = """
    Game Porting Toolkit (D3DMetal, which D3D12 games need) is not downloaded by Amphora: \
    the Gcenx archive contains Apple's D3DMetal under Apple's license. Read that license, \
    then install it yourself with `brew install --cask gcenx/wine/game-porting-toolkit`; \
    amphora doctor detects it.
    """
}

/// Written next to an engine Amphora installed, so what is on disk can always
/// be traced back to the exact archive and checksum it came from.
public struct EngineReceipt: Codable, Sendable, Equatable {
    public let id: String
    public let backend: String
    public let version: String
    public let url: String
    public let sha256: String
    public let installedAt: String
    /// Relative to the engine directory.
    public let wineBinary: String
    public let wineVersion: String?

    public static let fileName = "amphora-engine.json"

    /// Engines Amphora installed under `root`, newest first.
    public static func installed(root: URL = AmphoraPaths.engines) -> [(receipt: EngineReceipt, directory: URL)] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { name -> (EngineReceipt, URL)? in
            let dir = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
                  let receipt = try? JSONDecoder().decode(EngineReceipt.self, from: data) else { return nil }
            return (receipt, dir)
        }.sorted { Version.compare($0.0.version, $1.0.version) == .orderedDescending }
    }
}
