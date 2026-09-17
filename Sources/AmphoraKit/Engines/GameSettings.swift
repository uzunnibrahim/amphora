import Foundation

/// Per-game launch settings the dashboard remembers, kept in games.json under
/// Amphora's support folder.
public struct GameSettings: Codable, Sendable, Equatable {
    public var launchArguments: [String]
    /// The bottle to use when the same game is installed in more than one.
    /// A game is one game; which copy it runs from is a setting, not a second
    /// entry in the list.
    public var preferredBottle: String?

    public init(launchArguments: [String] = [], preferredBottle: String? = nil) {
        self.launchArguments = launchArguments
        self.preferredBottle = preferredBottle
    }
}

public enum GameSettingsStore {
    public static var file: URL { AmphoraPaths.support.appendingPathComponent("games.json") }

    /// Arguments verified on this project's machine, offered when a game has
    /// nothing saved and no recipe says otherwise. The Witcher 3's REDlauncher
    /// UI crashes under Wine; with --launcher-skip its prelauncher starts the
    /// game directly (2026-09-15). The recipe for that game carries the same
    /// argument, and takes precedence when one is present.
    public static let verifiedDefaults: [String: GameSettings] = [
        "steam:292030": GameSettings(launchArguments: ["--launcher-skip"]),
    ]

    public static func key(for game: InstalledGame) -> String {
        "\(game.store.rawValue):\(game.steamAppID.map(String.init) ?? game.epicAppName ?? game.name)"
    }

    public static func load(from url: URL = file) -> [String: GameSettings] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: GameSettings].self, from: data)) ?? [:]
    }

    public static func save(_ all: [String: GameSettings], to url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(all).write(to: url, options: .atomic)
    }

    /// What the user saved, else what the game's recipe launches it with, else
    /// what was verified here.
    public static func settings(for game: InstalledGame, in saved: [String: GameSettings],
                                recipeDefault: [String]? = nil) -> GameSettings {
        let key = key(for: game)
        if let saved = saved[key] { return saved }
        if let recipeDefault { return GameSettings(launchArguments: recipeDefault) }
        return verifiedDefaults[key] ?? GameSettings()
    }
}
