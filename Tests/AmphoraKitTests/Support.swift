import Foundation
@testable import AmphoraKit

enum TestPaths {
    /// The amphora-recipes checkout next to this repo, when there is one.
    /// Cross-repo tests are skipped without it rather than failing.
    static let recipesRepo: URL? = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AmphoraKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // amphora
            .deletingLastPathComponent() // Amphora
            .appendingPathComponent("amphora-recipes")
        let marker = url.appendingPathComponent("schema/recipe.schema.json").path
        return FileManager.default.fileExists(atPath: marker) ? url : nil
    }()

    static func yamlFiles(_ subdirectory: String) -> [URL] {
        guard let base = recipesRepo?.appendingPathComponent(subdirectory),
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        return names.filter { $0.hasSuffix(".yaml") }.sorted().map { base.appendingPathComponent($0) }
    }

    static func fixture(_ relativePath: String) -> URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(relativePath)
    }
}

/// Pinned date so staleness never depends on the day the suite runs. It moves
/// with the newest measurement in the recipe repo, since a source dated after
/// it reads as being in the future.
let pinnedToday = DateComponents(year: 2026, month: 9, day: 15)
