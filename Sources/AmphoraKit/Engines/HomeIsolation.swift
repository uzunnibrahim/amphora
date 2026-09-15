import Foundation

/// Keeps a bottle's user folders inside the bottle.
///
/// The first time a Windows program asks for Desktop, Documents, Downloads,
/// Music, Pictures, Videos or Templates and the folder is missing, Wine 11.0's
/// shell32 links it to the Mac folder of the same kind (`create_link`, through
/// mountmgr's `set_shell_folder`). On 2026-09-14 that put the Epic and Steam
/// shortcuts on the Mac desktop and The Witcher 3's saves in ~/Documents.
/// shell32 links only a folder that does not exist, so a real folder left in
/// place of the link stays a folder across prefix updates.
public enum HomeIsolation {
    public struct IsolationError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public struct Link: Sendable, Equatable {
        /// The link inside the prefix, e.g. `drive_c/users/<name>/Desktop`.
        public let folder: URL
        /// Where the link points, as stored in the link.
        public let target: String
        /// True for a folder Wine links itself, which is replaced by an empty
        /// folder. A link a CrossOver-derived build puts *inside* one, such as
        /// `Desktop/My Mac Desktop`, is only removed.
        public let isShellFolder: Bool

        public var name: String { folder.lastPathComponent }
    }

    /// The folders shell32 links, relative to a user folder in `drive_c/users`.
    static let shellFolders = ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos",
                               "AppData/Roaming/Microsoft/Windows/Templates"]

    /// Links into `home`: the shell folders themselves, as Wine 11.0 makes them,
    /// and the ones CrossOver-derived builds leave inside them (Whisky Wine
    /// 4.6.4-beta.1 keeps a real Desktop with `My Mac Desktop` in it).
    public static func links(prefix: URL, home: String = NSHomeDirectory()) -> [Link] {
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users")
        let homePath = URL(fileURLWithPath: home).standardizedFileURL.path
        var found: [Link] = []
        for user in ((try? fm.contentsOfDirectory(atPath: users.path)) ?? []).sorted() {
            for relative in shellFolders {
                let folder = users.appendingPathComponent(user).appendingPathComponent(relative)
                if let link = link(at: folder, homePath: homePath, isShellFolder: true) {
                    found.append(link)
                    continue  // A link is not walked into.
                }
                for child in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
                    if let link = link(at: folder.appendingPathComponent(child), homePath: homePath, isShellFolder: false) {
                        found.append(link)
                    }
                }
            }
        }
        return found
    }

    private static func link(at path: URL, homePath: String, isShellFolder: Bool) -> Link? {
        let fm = FileManager.default
        guard let destination = try? fm.destinationOfSymbolicLink(atPath: path.path) else { return nil }
        let resolved = URL(fileURLWithPath: destination, relativeTo: path.deletingLastPathComponent())
            .standardizedFileURL.path
        guard resolved == homePath || resolved.hasPrefix(homePath + "/") else { return nil }
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: resolved, isDirectory: &isDirectory), !isDirectory.boolValue { return nil }
        return Link(folder: path, target: destination, isShellFolder: isShellFolder)
    }

    /// Replaces every link into `home` with an empty folder and creates the shell
    /// folders that are still missing. Only links go; nothing in the Mac folder
    /// one pointed to is moved or deleted. Returns the links found, which a dry
    /// run leaves in place.
    @discardableResult
    public static func isolate(prefix: URL, home: String = NSHomeDirectory(), dryRun: Bool = false,
                               log: @Sendable (String) -> Void) throws -> [Link] {
        let found = links(prefix: prefix, home: home)
        let replaced = found.filter(\.isShellFolder).map(\.name)
        let inside = found.filter { !$0.isShellFolder }.map(\.name)
        if dryRun {
            if !replaced.isEmpty {
                log("folders  \(replaced.joined(separator: ", ")) would be kept inside the bottle instead of linked to your Mac's")
            }
            if !inside.isEmpty {
                log("folders  \(inside.joined(separator: ", ")) would be removed; they open into your Mac's folders")
            }
            return found
        }
        for link in found {
            // unlink(2) rather than removeItem: it can only ever remove the link itself.
            guard unlink(link.folder.path) == 0 else {
                throw IsolationError("could not remove the link \(ReportRenderer.tilde(link.folder.path)): \(String(cString: strerror(errno)))")
            }
            if link.isShellFolder {
                try FileManager.default.createDirectory(at: link.folder, withIntermediateDirectories: false)
            }
        }
        if !replaced.isEmpty {
            log("folders  \(replaced.joined(separator: ", ")) now live inside the bottle, not linked to your Mac's")
        }
        if !inside.isEmpty {
            log("folders  removed \(inside.joined(separator: ", ")), which opened into your Mac's folders")
        }
        try createMissingFolders(prefix: prefix)
        return found
    }

    /// Creates the shell folders a user folder does not have yet, quietly. Wine
    /// links one only when it is missing, so a folder that is already there can
    /// never become a link: the Epic launcher's installer, which makes a desktop
    /// shortcut, then leaves it inside the bottle.
    static func createMissingFolders(prefix: URL) throws {
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users")
        // Public already has its own folders, and nothing writes a user's files there.
        for user in ((try? fm.contentsOfDirectory(atPath: users.path)) ?? []).sorted() where user != "Public" {
            let home = users.appendingPathComponent(user)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: home.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            for relative in shellFolders {
                let folder = home.appendingPathComponent(relative)
                guard (try? fm.destinationOfSymbolicLink(atPath: folder.path)) == nil,
                      !fm.fileExists(atPath: folder.path) else { continue }
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
    }
}
