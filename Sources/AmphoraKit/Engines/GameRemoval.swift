import Foundation

/// Removing a game from the Mac: its files, and the store's own record that it
/// is installed.
///
/// The record matters as much as the files. Left behind, the store still
/// believes the game is there and offers to play it; removed, the store offers
/// to download it again, which is what somebody deleting a game expects.
public enum GameRemoval {
    public struct RemovalError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// What deleting would take with it, read before anything is removed.
    public struct Contents: Sendable {
        /// The game's own folder, when Amphora can see one.
        public let folder: URL?
        /// The store's record of the install.
        public let manifest: URL?
        /// What the files add up to on disk.
        public let sizeBytes: Int64

        public var isEmpty: Bool { folder == nil && manifest == nil }
    }

    public static func contents(of game: InstalledGame, in bottle: Bottle) -> Contents {
        let fm = FileManager.default
        let folder = game.installURL.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
        return Contents(folder: folder, manifest: manifest(of: game, in: bottle),
                        sizeBytes: folder.map(size(of:)) ?? 0)
    }

    /// The store's record. Steam writes one `.acf` per game beside its library;
    /// Epic writes a `.item` under ProgramData. Both are found by searching,
    /// because a library can sit anywhere the user pointed the client at.
    static func manifest(of game: InstalledGame, in bottle: Bottle) -> URL? {
        let fm = FileManager.default
        let drive = bottle.url.appendingPathComponent("drive_c")
        let wanted: String
        switch game.store {
        case .steam:
            guard let appID = game.steamAppID else { return nil }
            wanted = "appmanifest_\(appID).acf"
        case .epic:
            guard let name = game.epicAppName else { return nil }
            wanted = "\(name).item"
        }
        guard let walker = fm.enumerator(at: drive, includingPropertiesForKeys: nil,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in walker where url.lastPathComponent == wanted {
            return url
        }
        return nil
    }

    static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Deletes the game. `confirmed` is the caller saying somebody was shown
    /// what goes and said yes; nothing is deleted without it.
    public static func remove(_ game: InstalledGame, in bottle: Bottle, confirmed: Bool,
                              dryRun: Bool = false,
                              log: @Sendable (String) -> Void) throws {
        guard bottle.kind == .amphora else {
            throw RemovalError("\(bottle.name) is a CrossOver bottle; Amphora does not delete from those")
        }
        let held = contents(of: game, in: bottle)
        guard !held.isEmpty else {
            throw RemovalError("Amphora cannot see any files for \(game.name)")
        }
        log("game     \(game.name) (\(DoctorReport.gib(held.sizeBytes)))")
        if let folder = held.folder { log("folder   \(ReportRenderer.tilde(folder.path))") }
        if let manifest = held.manifest { log("record   \(ReportRenderer.tilde(manifest.path))") }
        if dryRun {
            log("dry run  nothing was deleted")
            return
        }
        guard confirmed else {
            throw RemovalError("deleting \(game.name) needs to be confirmed")
        }
        let fm = FileManager.default
        if let folder = held.folder { try fm.removeItem(at: folder) }
        // The record goes last: with the files gone and the record left, the
        // store would offer to play something that is not there.
        if let manifest = held.manifest { try fm.removeItem(at: manifest) }
        log("deleted  \(game.name)")
    }
}
