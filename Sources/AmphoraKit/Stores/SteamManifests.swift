import Foundation

/// `steamapps/appmanifest_<appid>.acf`.
///
/// `LastOwner` is deliberately not read: it is a SteamID64, and nothing Amphora
/// produces may carry it off the machine.
public struct SteamAppManifest: Sendable, Equatable {
    public let appid: Int
    public let name: String
    public let installdir: String
    public let sizeOnDisk: Int64?
    public let bytesToDownload: Int64?
    public let bytesDownloaded: Int64?

    /// The reading verified on a real half-downloaded install (StateFlags 1042):
    /// fewer bytes downloaded than required. StateFlags bits themselves are not
    /// interpreted, because their meaning has not been verified here.
    public var downloadIncomplete: Bool {
        guard let want = bytesToDownload, let have = bytesDownloaded else { return false }
        return have < want
    }

    public init(parsing text: String) throws {
        let root = try KeyValues.parse(text)
        guard let state = root["AppState"] else {
            throw KeyValues.ParseError(description: "no AppState block")
        }
        guard let appid = state["appid"]?.string.flatMap(Int.init), let name = state["name"]?.string else {
            throw KeyValues.ParseError(description: "AppState lacks appid or name")
        }
        self.appid = appid
        self.name = name
        self.installdir = state["installdir"]?.string ?? ""
        self.sizeOnDisk = state["SizeOnDisk"]?.string.flatMap { Int64($0) }
        self.bytesToDownload = state["BytesToDownload"]?.string.flatMap { Int64($0) }
        self.bytesDownloaded = state["BytesDownloaded"]?.string.flatMap { Int64($0) }
    }
}

/// `steamapps/libraryfolders.vdf`: where Steam keeps games, as Windows paths.
public struct SteamLibraryFolders: Sendable, Equatable {
    public struct Library: Sendable, Equatable {
        /// Windows path, e.g. `C:\Program Files (x86)\Steam`.
        public let path: String
        public let appids: [Int]
    }

    public let libraries: [Library]

    public init(parsing text: String) throws {
        let root = try KeyValues.parse(text)
        guard let folders = root["libraryfolders"] else {
            throw KeyValues.ParseError(description: "no libraryfolders block")
        }
        libraries = folders.entries.compactMap { entry in
            guard let path = entry.value["path"]?.string else { return nil }
            let appids = (entry.value["apps"]?.entries ?? []).compactMap { Int($0.key) }
            return Library(path: path, appids: appids)
        }
    }
}
