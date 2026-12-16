import Foundation

/// What it takes to put a bottle back the way it was before a recipe.
///
/// Apply reads every value before it writes it, so undo restores what was
/// there rather than guessing that "not set" was the original state.
public struct Rollback: Codable, Sendable, Equatable {
    public struct RegistryValue: Codable, Sendable, Equatable {
        public let key: String
        public let name: String
        /// What the value held before, or nil when there was none.
        public let type: String?
        public let data: String?
    }

    public struct GameFile: Codable, Sendable, Equatable {
        /// Windows paths inside the prefix.
        public let path: String
        /// The copy made before the first edit, when the recipe asked for one.
        public let backup: String?
        /// The one value that was changed. With these undo changes that value
        /// back and leaves alone whatever the game has written since; records
        /// made before they were kept have only the backup to go on.
        public var pointer: String?
        public var from: String?
        public var to: String?
    }

    public struct Artifact: Codable, Sendable, Equatable {
        /// Windows path inside the prefix.
        public let installTo: String
        /// File name beside it holding what was there before, if one was kept.
        public let backup: String?
        /// False when nothing was there before, so undo just removes the file.
        public let replaced: Bool
    }

    public var registry: [RegistryValue] = []
    /// Variables the recipe changed and what they held before.
    public var environment: [String: String] = [:]
    /// Variables the recipe added, which undo removes.
    public var environmentAdded: [String] = []
    public var gameFiles: [GameFile] = []
    /// DXVK stays: other programs in the same bottle may be using it by now,
    /// and its own backup folder is next to the files it replaced.
    public var placedDXVK = false
    /// Files the recipe installed. Absent in records made before undo knew
    /// how to take them out again.
    public var artifacts: [Artifact]?
}

/// One recipe's mark in a bottle, in `amphora-applied.json`.
public struct AppliedRecipe: Codable, Sendable, Equatable {
    public let appliedAt: String
    public let engine: String
    public let actions: [String]
    /// Absent for recipes applied before Amphora recorded how to undo them.
    public var rollback: Rollback?
    /// True when apply stopped part of the way. The record is kept so undo can
    /// put back what did get written, and the recipe does not count as applied.
    public var partial: Bool?

    public static let fileName = "amphora-applied.json"

    public static func all(in bottle: Bottle) -> [String: AppliedRecipe] {
        guard let data = try? Data(contentsOf: bottle.url.appendingPathComponent(fileName)) else { return [:] }
        return (try? JSONDecoder().decode([String: AppliedRecipe].self, from: data)) ?? [:]
    }

    public static func write(_ entries: [String: AppliedRecipe], to bottle: Bottle) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: bottle.url.appendingPathComponent(fileName))
    }
}
