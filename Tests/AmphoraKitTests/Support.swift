import Foundation
@testable import AmphoraKit

enum TestPaths {
    /// The `recipes` folder of this repo: the recipes themselves, and beside
    /// them the schema, the Python validator and the recipes that must fail.
    /// Tests that read it are skipped rather than failed if it is not there,
    /// which is the case for a copy of the sources without it.
    static let recipesRepo: URL? = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AmphoraKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // the repo
            .appendingPathComponent("recipes")
        let marker = url.appendingPathComponent("schema/recipe.schema.json").path
        return FileManager.default.fileExists(atPath: marker) ? url : nil
    }()

    static func yamlFiles(_ subdirectory: String) -> [URL] {
        guard let root = recipesRepo else { return [] }
        let base = subdirectory.isEmpty ? root : root.appendingPathComponent(subdirectory)
        guard
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        return names.filter { $0.hasSuffix(".yaml") }.sorted().map { base.appendingPathComponent($0) }
    }

    static func fixture(_ relativePath: String) -> URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(relativePath)
    }
}

/// Pinned date so staleness never depends on the day the suite runs. It moves
/// with the newest measurement in the recipes, since a source dated after
/// it reads as being in the future.
let pinnedToday = DateComponents(year: 2026, month: 9, day: 15)
