import Foundation

/// Whether a store is signed in inside a bottle, read from the client's own
/// files. Deliberately thin: no account name, no SteamID, no Epic account ID and
/// no token value ever leaves this type.
public struct StoreAccountStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case clientNotInstalled
        case notSignedIn
        /// `displayName` is Steam's PersonaName (the public nickname); Epic has none here.
        case signedIn(displayName: String?, remembered: Bool)
    }

    public let store: String
    public let bottleName: String
    public let state: State
}

public enum AccountScanner {
    public static func scan(bottles: [Bottle]) -> [StoreAccountStatus] {
        bottles.filter { $0.kind == .amphora }.flatMap { bottle in
            [steam(in: bottle), epic(in: bottle)].compactMap { $0 }
        }
    }

    /// Steam keeps remembered accounts in config/loginusers.vdf (verified in an
    /// Amphora bottle, 2026-09-15). Absent when the client is not installed.
    static func steam(in bottle: Bottle) -> StoreAccountStatus? {
        let root = bottle.url.appendingPathComponent("drive_c/Program Files (x86)/Steam")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("steam.exe").path) else { return nil }
        let file = root.appendingPathComponent("config/loginusers.vdf")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            return StoreAccountStatus(store: "steam", bottleName: bottle.name, state: .notSignedIn)
        }
        return StoreAccountStatus(store: "steam", bottleName: bottle.name, state: steamState(loginUsers: text))
    }

    /// The first remembered user's nickname. Most recent wins when several exist.
    static func steamState(loginUsers text: String) -> StoreAccountStatus.State {
        guard let users = (try? KeyValues.parse(text))?["users"], !users.entries.isEmpty else { return .notSignedIn }
        let blocks = users.entries.map(\.value)
        let chosen = blocks.first { $0["MostRecent"]?.string == "1" } ?? blocks[0]
        let persona = chosen["PersonaName"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        return .signedIn(displayName: persona, remembered: chosen["RememberPassword"]?.string == "1")
    }

    /// Epic keeps its login in Saved/Config/WindowsEditor/GameUserSettings.ini
    /// (verified; not "Windows"). Only whether [RememberMe] holds data is read.
    static func epic(in bottle: Bottle) -> StoreAccountStatus? {
        let fm = FileManager.default
        let launcher = bottle.url.appendingPathComponent("drive_c/Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe")
        guard fm.fileExists(atPath: launcher.path) else { return nil }
        let users = bottle.url.appendingPathComponent("drive_c/users")
        let names = ((try? fm.contentsOfDirectory(atPath: users.path)) ?? []).filter { $0 != "Public" }
        for name in names {
            for flavour in ["WindowsEditor", "Windows"] {
                let ini = users.appendingPathComponent("\(name)/AppData/Local/EpicGamesLauncher/Saved/Config/\(flavour)/GameUserSettings.ini")
                if let text = try? String(contentsOf: ini, encoding: .utf8) {
                    return StoreAccountStatus(store: "epic", bottleName: bottle.name, state: epicState(gameUserSettings: text))
                }
            }
        }
        return StoreAccountStatus(store: "epic", bottleName: bottle.name, state: .notSignedIn)
    }

    static func epicState(gameUserSettings text: String) -> StoreAccountStatus.State {
        var section = ""
        var enabled = false
        var hasData = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), line.hasSuffix("]") { section = String(line.dropFirst().dropLast()); continue }
            guard section == "RememberMe", let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq]
            let valueIsEmpty = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).isEmpty
            if key == "Enable" { enabled = !valueIsEmpty && line[line.index(after: eq)...].lowercased().hasPrefix("true") }
            if key == "Data" { hasData = !valueIsEmpty }
        }
        return enabled && hasData ? .signedIn(displayName: nil, remembered: true) : .notSignedIn
    }
}
