import CryptoKit
import Foundation

/// Downloads a pinned Wine build, refuses it unless the sha256 matches, and
/// unpacks it under ``AmphoraPaths/engines``.
public struct EngineInstaller: Sendable {
    public struct InstallError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public let release: EngineRelease
    public let root: URL
    public let downloads: URL

    public init(release: EngineRelease, root: URL = AmphoraPaths.engines, downloads: URL = AmphoraPaths.downloads) {
        self.release = release
        self.root = root
        self.downloads = downloads
    }

    public var target: URL { root.appendingPathComponent(release.id) }

    @discardableResult
    public func install(dryRun: Bool = false, log: @escaping @Sendable (String) -> Void) throws -> EngineReceipt? {
        let fm = FileManager.default
        // Prefixed with the release id: frankea publishes every version as plain
        // "Libraries.tar.gz", which would otherwise collide in the cache.
        let archive = downloads.appendingPathComponent("\(release.id)-\(release.url.lastPathComponent)")
        if fm.fileExists(atPath: target.appendingPathComponent(EngineReceipt.fileName).path) {
            throw InstallError("\(release.id) is already installed at \(ReportRenderer.tilde(target.path))")
        }

        log("engine   \(release.id)")
        log("download \(release.url.absoluteString) (\(release.size / 1_000_000) MB)")
        log("verify   sha256 \(release.sha256)")
        log("install  \(ReportRenderer.tilde(target.path))")
        if dryRun { return nil }

        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        if fm.fileExists(atPath: archive.path), (try? Self.sha256(of: archive)) == release.sha256 {
            log("         archive already downloaded and verified")
        } else {
            try Self.download(release.url, to: archive, expectedSize: release.size, log: log)
            let actual = try Self.sha256(of: archive)
            guard actual == release.sha256 else {
                try? fm.removeItem(at: archive)
                throw InstallError("sha256 mismatch for \(archive.lastPathComponent): expected \(release.sha256), got \(actual). The download was deleted.")
            }
            log("         sha256 matches")
        }

        // An install that was killed never ran its clean-up. Extraction is
        // given fifteen minutes, so a staging folder older than an hour belongs
        // to nothing that is still running.
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(".staging-") {
            let stale = root.appendingPathComponent(name)
            let made = (try? fm.attributesOfItem(atPath: stale.path))?[.creationDate] as? Date
            if let made, Date().timeIntervalSince(made) > 3600 { try? fm.removeItem(at: stale) }
        }
        let staging = root.appendingPathComponent(".staging-\(release.id)-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        log("         extracting")
        // bsdtar detects xz and gzip itself.
        guard let untar = Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", staging.path], timeout: 900), untar.status == 0 else {
            throw InstallError("could not extract \(archive.lastPathComponent)")
        }
        guard let wine = Self.findWineBinary(in: staging) else {
            throw InstallError("\(archive.lastPathComponent) has no wine binary in a known layout")
        }

        var environment = ProcessInfo.processInfo.environment
        environment["WINEDEBUG"] = "-all"
        let version = Shell.run(wine.path, ["--version"], environment: environment, timeout: 60)?
            .output.trimmingCharacters(in: .whitespacesAndNewlines)

        let relative = String(wine.path.dropFirst(staging.path.count + 1))
        let receipt = EngineReceipt(
            id: release.id, backend: release.backend, version: release.version,
            url: release.url.absoluteString, sha256: release.sha256,
            installedAt: ISO8601DateFormatter().string(from: Date()),
            wineBinary: relative, wineVersion: version)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: staging.appendingPathComponent(EngineReceipt.fileName))
        try fm.moveItem(at: staging, to: target)

        log("         installed: \(version ?? "wine --version gave no output")")
        if !Rosetta.canRunIntelCode() {
            log("note     Rosetta 2 is not installed; this engine cannot run until it is (\(Rosetta.installCommand))")
        }
        // Whisky's 4.x libraries carry GStreamer in lib/gstreamer-1.0; Gcenx builds
        // expect the system framework their Homebrew cask depends on.
        let wineRoot = target.appendingPathComponent(relative).deletingLastPathComponent().deletingLastPathComponent()
        if !fm.fileExists(atPath: wineRoot.appendingPathComponent("lib/gstreamer-1.0").path),
           !fm.fileExists(atPath: "/Library/Frameworks/GStreamer.framework") {
            log("note     this engine carries no GStreamer, so videos inside games may not play")
        }
        return receipt
    }

    // MARK: - Helpers

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Two verified layouts: Gcenx builds put Wine in an app bundle
    /// (`Wine Staging.app/Contents/Resources/wine/bin/wine`, per the Homebrew cask),
    /// frankea's Whisky libraries in `Libraries/Wine/bin/wine`.
    static func findWineBinary(in directory: URL) -> URL? {
        let fm = FileManager.default
        for name in ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() where name.hasSuffix(".app") {
            let wine = directory.appendingPathComponent(name).appendingPathComponent("Contents/Resources/wine/bin/wine")
            if fm.isExecutableFile(atPath: wine.path) { return wine }
        }
        let whisky = directory.appendingPathComponent("Libraries/Wine/bin/wine")
        return fm.isExecutableFile(atPath: whisky.path) ? whisky : nil
    }

    static func download(_ url: URL, to destination: URL, expectedSize: Int64, log: @escaping @Sendable (String) -> Void) throws {
        let delegate = DownloadDelegate(destination: destination, log: log)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.downloadTask(with: url).resume()
        delegate.done.wait()
        session.finishTasksAndInvalidate()
        if let error = delegate.error { throw InstallError("download failed: \(error.localizedDescription)") }
        guard delegate.status == 200 else { throw InstallError("download failed with HTTP \(delegate.status.map(String.init) ?? "?")") }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let log: @Sendable (String) -> Void
    let done = DispatchSemaphore(value: 0)
    var error: Error?
    var status: Int?
    private var lastDecile = -1

    init(destination: URL, log: @escaping @Sendable (String) -> Void) {
        self.destination = destination
        self.log = log
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        if percent / 10 != lastDecile {
            lastDecile = percent / 10
            log("         \(percent)% of \(totalBytesExpectedToWrite / 1_000_000) MB")
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        // The temporary file is deleted when this method returns, so move it now.
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            self.error = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { self.error = error }
        done.signal()
    }
}

extension EngineInstaller {
    /// Deletes an engine Amphora installed.
    ///
    /// A bottle keeps the id of the engine it was made with and runs everything
    /// through that engine, so an engine still named by a bottle is refused:
    /// deleting it would leave the bottle unable to start anything.
    public static func remove(id: String, root: URL = AmphoraPaths.engines,
                              bottles: [Bottle] = BottleScanner.scanAmphora(),
                              dryRun: Bool = false,
                              log: @Sendable (String) -> Void) throws {
        guard let installed = EngineReceipt.installed(root: root).first(where: { $0.receipt.id == id }) else {
            throw InstallError("\(id) is not installed")
        }
        let users = bottles.filter { $0.engineID == id }.map(\.name)
        guard users.isEmpty else {
            throw InstallError("\(id) is the engine of \(users.map { "\"\($0)\"" }.joined(separator: ", ")); delete those bottles first, or keep the engine")
        }
        log("engine   \(id)")
        log("path     \(ReportRenderer.tilde(installed.directory.path))")
        if dryRun {
            log("dry run  nothing was deleted")
            return
        }
        try FileManager.default.removeItem(at: installed.directory)
        log("deleted  \(id)")
    }
}
