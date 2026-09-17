import Foundation

/// Where a game's own store art is, so a list of games can look like one.
///
/// Nothing here asks a store for anything on its own: the client has usually
/// already put the art inside the bottle, and only a game whose art no bottle
/// holds is fetched, once, from the same CDN the client itself uses.
public enum GameArt {
    /// The file names Steam gives the art it caches, widest first: the header
    /// is the shape a row wants, the capsule is the portrait cover.
    static let steamNames = ["library_header.jpg", "library_capsule.jpg", "header.jpg"]

    /// Steam caches store art inside the prefix, under
    /// `appcache/librarycache/<appid>/<content hash>/library_header.jpg`. The
    /// hash folder changes whenever the art does, so the file is found by name
    /// rather than by a path that would go stale.
    public static func steamArtInBottles(appID: Int, bottles: [Bottle]) -> URL? {
        let fm = FileManager.default
        for bottle in bottles {
            let cache = bottle.url
                .appendingPathComponent("drive_c/Program Files (x86)/Steam/appcache/librarycache/\(appID)")
            guard fm.fileExists(atPath: cache.path) else { continue }
            var found: [String: URL] = [:]
            if let walker = fm.enumerator(at: cache, includingPropertiesForKeys: nil) {
                for case let url as URL in walker where steamNames.contains(url.lastPathComponent) {
                    found[url.lastPathComponent] = url
                }
            }
            if let best = steamNames.compactMap({ found[$0] }).first { return best }
        }
        return nil
    }

    /// The same art on Steam's CDN, for a game no bottle has cached yet. The
    /// address is the store's public one and carries nothing about the user.
    public static func steamHeaderURL(appID: Int) -> URL {
        URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/header.jpg")!
    }

    /// The art already on disk: what a bottle cached, else what was fetched
    /// earlier. Nothing is downloaded here, so an icon can be built from it
    /// without waiting on the network.
    public static func artOnDisk(for game: InstalledGame, bottles: [Bottle]) -> URL? {
        guard let appID = game.steamAppID else { return nil }
        if let local = steamArtInBottles(appID: appID, bottles: bottles) { return local }
        let cached = cachedCopy(appID: appID)
        return FileManager.default.fileExists(atPath: cached.path) ? cached : nil
    }

    /// Where a fetched copy is kept, so it is fetched once.
    public static func cachedCopy(appID: Int, root: URL = AmphoraPaths.artwork) -> URL {
        root.appendingPathComponent("steam-\(appID)-header.jpg")
    }
}
