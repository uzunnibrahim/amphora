import Foundation

/// A Wine build Amphora may download.
public struct EngineRelease: Sendable, Equatable {
    /// The value recipes use in `requires.engine.backend`.
    public let backend: String
    public let version: String
    public let url: URL
    public let sha256: String
    public let size: Int64
    /// Published by its maker as a beta: installed only when asked for by exact
    /// version, and never picked as a default.
    public var prerelease = false

    /// Not a release: a beta, or one of Wine's own staging and development
    /// branches. Amphora runs these perfectly well, but does not put them in
    /// front of someone who only wants the version that is finished.
    public var isPreview: Bool { prerelease || EngineCatalog.previewBackends.contains(backend) }

    public var id: String { "\(backend)-\(version)" }
}

public enum EngineCatalog {
    /// Pinned from GitHub release API asset digests: Gcenx/macOS_Wine_builds 11.17
    /// (published 2026-09-11) and frankea/Whisky v3.1.1 (published 2026-06-13), read
    /// 2026-09-14; frankea/Whisky v4.6.4-beta.1, read 2026-09-15.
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
        // frankea/Whisky v4.6.4-beta.1 Libraries.tar.gz, published 2026-08-29 as a
        // prerelease ("Beta engine. Not installed automatically."); digest from the
        // release API, matched after download on 2026-09-15. Its notes put it on
        // Wine 11.16. It carries DXVK-macOS 1.10.3, DXMT 0.80, GStreamer and Wine Mono
        // 11.3.0 (the version its mscoree asks for), and its winemac.so exports
        // macdrv_functions. No Apple D3DMetal: the only GPTK-named files are Whisky's
        // own two shims in lib/gptk-video, for a D3DMetal the user brings. Offered for
        // its ncrypt, which creates ECDSA_P256 keys (added in Wine 11.1, commit
        // 0a13e4af): on Wine 11.0 the Epic launcher cannot create its DPoP key, and
        // its sign-in fails with EOS_NotConfigured.
        EngineRelease(
            backend: "whiskywine", version: "4.6.4-beta.1",
            url: URL(string: "https://github.com/frankea/Whisky/releases/download/v4.6.4-beta.1/Libraries.tar.gz")!,
            sha256: "c8e6a10dfeb54fc16d3dd3382ee2e9d2cec3eb1f5641613cad8b07903818cb12",
            size: 481_348_675, prerelease: true),
    ]

    /// Wine's own branches. Everything they build is a real build; none of them
    /// is the release someone is asking for when they ask for one.
    public static let previewBackends: Set<String> = ["wine-staging", "wine-devel"]

    /// `wine-staging` (the newest pinned build of that branch) or
    /// `whiskywine@4.6.4-beta.1` (exactly that one, beta or not).
    public static func release(for spec: String) -> EngineRelease? {
        let parts = spec.split(separator: "@", maxSplits: 1).map(String.init)
        guard let backend = parts.first else { return nil }
        let candidates = pinned.filter { $0.backend == backend }
        if parts.count == 2 { return candidates.first { $0.version == parts[1] } }
        // Naming a backend is already a choice, so a branch that publishes
        // nothing else still answers to its own name; a backend that does have
        // a finished build keeps its betas behind an exact version.
        let finished = candidates.filter { !$0.prerelease }
        return (finished.isEmpty ? candidates : finished)
            .max { Version.compare($0.version, $1.version) == .orderedAscending }
    }

    public static let gptkGuidance = """
    Game Porting Toolkit (D3DMetal, which D3D12 games need) is not downloaded by Amphora: \
    the Gcenx archive contains Apple's D3DMetal under Apple's license. Read that license, \
    then install it yourself with `brew install --cask gcenx/wine/game-porting-toolkit`; \
    amphora doctor detects it.
    """
}

/// Something unpacked over an engine after its own archive: a graphics layer
/// its build does not carry. Recorded in the receipt so two installs of the
/// same Wine version can be told apart, and so a layer its own maker calls
/// experimental can be kept out of the lists.
public struct EngineLayer: Codable, Sendable, Equatable {
    public let name: String
    public var version: String?
    public var url: String?
    public var sha256: String?
    public var installedFrom: String?
    public var experimental: Bool?

    public var isExperimental: Bool { experimental == true }

    /// "DXMT 0.80". Short names are the stack's own initials, so they read as
    /// initials rather than as a word.
    public var label: String {
        let stack = name.count <= 5 ? name.uppercased() : name
        return version.map { "\(stack) \($0)" } ?? stack
    }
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
    /// Layers added over the archive, if any.
    public var layers: [EngineLayer]?

    public static let fileName = "amphora-engine.json"

    /// A version with a prerelease tag, such as `4.6.4-beta.1`.
    public var isPrerelease: Bool { version.contains("-") }

    /// Carries a layer its own maker calls experimental.
    public var isExperimental: Bool { layers?.contains(where: \.isExperimental) ?? false }

    /// Kept out of the default lists. A beta, an experimental layer or one of
    /// Wine's own branches is something to reach for on purpose, not to scroll
    /// past every time.
    public var isPreview: Bool {
        isPrerelease || isExperimental || EngineCatalog.previewBackends.contains(backend)
    }

    /// What tells this install apart from the plain build of the same version.
    public var layerLabel: String? {
        let labels = (layers ?? []).map(\.label)
        return labels.isEmpty ? nil : labels.joined(separator: " + ")
    }

    /// Engines Amphora installed under `root`, newest first.
    public static func installed(root: URL = AmphoraPaths.engines) -> [(receipt: EngineReceipt, directory: URL)] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        // A dot-folder is an install still being staged, or one that was cut short.
        return names.filter { !$0.hasPrefix(".") }.compactMap { name -> (EngineReceipt, URL)? in
            let dir = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
                  let receipt = try? JSONDecoder().decode(EngineReceipt.self, from: data) else { return nil }
            return (receipt, dir)
        }.sorted { Version.compare($0.0.version, $1.0.version) == .orderedDescending }
    }
}
