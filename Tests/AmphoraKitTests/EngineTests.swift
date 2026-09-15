import Foundation
import Testing
@testable import AmphoraKit

@Suite("Engines")
struct EngineTests {
    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func catalogPicksNewestOrExactVersionAndNeverOffersGPTK() {
        #expect(EngineCatalog.release(for: "wine-staging")?.version == "11.17")
        #expect(EngineCatalog.release(for: "wine-devel@11.17")?.backend == "wine-devel")
        #expect(EngineCatalog.release(for: "wine-staging@1.0") == nil)
        #expect(EngineCatalog.release(for: "gptk") == nil, "the GPTK archive carries D3DMetal and must stay user-supplied")
        #expect(EngineCatalog.release(for: "whiskywine")?.version == "3.1.1", "a beta is never picked by backend alone")
        #expect(EngineCatalog.release(for: "whiskywine@4.6.4-beta.1")?.prerelease == true)
        for release in EngineCatalog.pinned {
            #expect(release.sha256.count == 64 && release.sha256.allSatisfy { "0123456789abcdef".contains($0) })
            #expect(release.url.scheme == "https")
        }
    }

    @Test func betaReceiptsAreMarked() {
        func receipt(_ version: String) -> EngineReceipt {
            EngineReceipt(id: "whiskywine-\(version)", backend: "whiskywine", version: version,
                          url: "https://example.invalid", sha256: String(repeating: "0", count: 64),
                          installedAt: "2026-09-15T00:00:00Z", wineBinary: "Libraries/Wine/bin/wine", wineVersion: nil)
        }
        #expect(receipt("4.6.4-beta.1").isPrerelease)
        #expect(!receipt("3.1.1").isPrerelease)
    }

    @Test func sha256MatchesTheStandardTestVector() throws {
        let dir = try tempDir("sha")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: file)
        #expect(try EngineInstaller.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func findsWineInsideTheAppBundleOnly() throws {
        let dir = try tempDir("layout")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(EngineInstaller.findWineBinary(in: dir) == nil)

        let bin = dir.appendingPathComponent("Wine Staging.app/Contents/Resources/wine/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let wine = bin.appendingPathComponent("wine")
        FileManager.default.createFile(atPath: wine.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        #expect(EngineInstaller.findWineBinary(in: dir)?.lastPathComponent == "wine")
    }

    @Test func findsWineInWhiskyLibrariesLayout() throws {
        let dir = try tempDir("whisky-layout")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("Libraries/Wine/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.appendingPathComponent("wine").path, contents: Data(), attributes: [.posixPermissions: 0o755])
        #expect(EngineInstaller.findWineBinary(in: dir)?.path.hasSuffix("Libraries/Wine/bin/wine") == true)
    }

    private func writeReceipt(in root: URL, version: String = "11.17") throws -> URL {
        let engineDir = root.appendingPathComponent("wine-staging-\(version)")
        let bin = engineDir.appendingPathComponent("Wine Staging.app/Contents/Resources/wine/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.appendingPathComponent("wine").path, contents: Data(), attributes: [.posixPermissions: 0o755])
        let receipt = EngineReceipt(id: "wine-staging-\(version)", backend: "wine-staging", version: version,
                                    url: "https://example.invalid/wine.tar.xz", sha256: String(repeating: "0", count: 64),
                                    installedAt: "2026-09-14T00:00:00Z",
                                    wineBinary: "Wine Staging.app/Contents/Resources/wine/bin/wine", wineVersion: "wine-\(version) (Staging)")
        try JSONEncoder().encode(receipt).write(to: engineDir.appendingPathComponent(EngineReceipt.fileName))
        return engineDir
    }

    @Test func receiptsAreListedNewestFirstAndProbed() throws {
        let root = try tempDir("engines")
        let apps = try tempDir("apps")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: apps)
        }
        _ = try writeReceipt(in: root, version: "11.9")
        _ = try writeReceipt(in: root, version: "11.17")
        #expect(EngineReceipt.installed(root: root).map(\.receipt.version) == ["11.17", "11.9"])

        let engines = EngineProbe.probe(applications: apps, runVersionCommand: false, amphoraEngines: root)
        #expect(engines.map(\.backend) == ["wine-staging", "wine-staging"])
        #expect(engines.first?.wineBinary != nil)
        #expect(engines.first?.name == "Wine Staging 11.17 (Amphora)")
    }

    @Test func refusesToInstallOverAnExistingEngine() throws {
        let root = try tempDir("existing")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeReceipt(in: root)
        let installer = EngineInstaller(release: EngineCatalog.release(for: "wine-staging@11.17")!, root: root,
                                        downloads: root.appendingPathComponent("dl"))
        #expect(throws: EngineInstaller.InstallError.self) { try installer.install(log: { _ in }) }
    }

    @Test func dryRunWritesNothing() throws {
        let root = try tempDir("dry")
        defer { try? FileManager.default.removeItem(at: root) }
        let engines = root.appendingPathComponent("Engines")
        let downloads = root.appendingPathComponent("Downloads")
        let installer = EngineInstaller(release: EngineCatalog.release(for: "wine-staging")!, root: engines, downloads: downloads)
        #expect(try installer.install(dryRun: true, log: { _ in }) == nil)
        #expect(!FileManager.default.fileExists(atPath: engines.path))
        #expect(!FileManager.default.fileExists(atPath: downloads.path))
    }
}
