import Foundation

/// Per-game launch settings the dashboard remembers, kept in games.json under
/// Amphora's support folder.
public struct GameSettings: Codable, Sendable, Equatable {
    public var launchArguments: [String]

    public init(launchArguments: [String] = []) {
        self.launchArguments = launchArguments
    }
}

public enum GameSettingsStore {
    public static var file: URL { AmphoraPaths.support.appendingPathComponent("games.json") }

    /// Arguments verified on this project's machine, offered when a game has
    /// nothing saved. The Witcher 3's REDlauncher UI crashes under Wine; with
    /// --launcher-skip its prelauncher starts the game directly (2026-09-15).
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

    public static func settings(for game: InstalledGame, in saved: [String: GameSettings]) -> GameSettings {
        let key = key(for: game)
        return saved[key] ?? verifiedDefaults[key] ?? GameSettings()
    }
}
