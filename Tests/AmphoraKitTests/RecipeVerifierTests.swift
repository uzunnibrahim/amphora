import Foundation
import Testing
@testable import AmphoraKit

@Suite("Recipe verifier")
struct RecipeVerifierTests {
    let verifier = RecipeVerifier(today: pinnedToday)

    @Test("every published recipe has zero errors", .enabled(if: TestPaths.recipesRepo != nil),
          arguments: TestPaths.yamlFiles("recipes"))
    func publishedRecipesPass(url: URL) {
        let report = verifier.verify(fileAt: url)
        #expect(report.errors.isEmpty, "\(report.errors.map { "\($0.location): \($0.message)" })")
    }

    @Test("every recipe under tests/invalid is rejected", .enabled(if: TestPaths.recipesRepo != nil),
          arguments: TestPaths.yamlFiles("tests/invalid"))
    func invalidRecipesFail(url: URL) {
        #expect(!verifier.verify(fileAt: url).errors.isEmpty)
    }

    /// Same file, same verdict as tools/validate.py -- counts were taken from
    /// the Python validator's output for these exact files.
    @Test("error and warning counts match the Python validator", .enabled(if: TestPaths.recipesRepo != nil),
          arguments: [
            ("tests/invalid/bad-shape.yaml", 14, 3),
            ("tests/invalid/crack-mention.yaml", 2, 0),
            ("tests/invalid/privacy-leak.yaml", 4, 0),
            ("tests/invalid/game-file-outside.yaml", 2, 1),
            ("tests/invalid/steam-app-mismatch.yaml", 1, 0),
            ("recipes/anno-117-pax-romana.yaml", 0, 2),
            ("recipes/red-dead-redemption-2.yaml", 0, 1),
            ("recipes/the-witcher-3-wild-hunt.yaml", 0, 1),
          ])
    func parityWithPython(file: String, errors: Int, warnings: Int) {
        let report = verifier.verify(fileAt: TestPaths.recipesRepo!.appendingPathComponent(file))
        #expect(report.errors.count == errors, "\(report.errors.map(\.message))")
        #expect(report.warnings.count == warnings, "\(report.warnings.map(\.message))")
    }

    private func findings(_ yaml: String, file: String = "x.yaml") -> [Finding] {
        verifier.verify(text: yaml, fileName: file)
    }

    private let minimal = """
    schema: 1
    id: x
    game: { name: "X", stores: [{ store: steam, steam_appid: 1 }] }
    requires: { engine: { backend: crossover }, graphics: { stack: d3dmetal } }
    sources: [{ claim: "c", accessed_on: "2026-09-01" }]
    """

    @Test func minimalRecipeIsClean() {
        #expect(findings(minimal).isEmpty)
    }

    @Test func unquotedDateIsRejectedLikePyYAML() {
        let yaml = minimal.replacingOccurrences(of: #"accessed_on: "2026-09-01""#, with: "accessed_on: 2026-09-01")
        #expect(findings(yaml).contains { $0.severity == .error && $0.location.contains("accessed_on") })
    }

    @Test func singleBackslashWindowsProfilePathIsCaught() {
        let yaml = minimal + "\nnotes: ['saves live in C:\\Users\\ibrahim\\Documents']"
        #expect(findings(yaml).contains { $0.message.contains("Windows user profile path") })
    }

    @Test func plainWinePrefixUserFolderIsCaughtButCrossoverIsNot() {
        #expect(findings(minimal + "\nnotes: ['saves in drive_c/users/ibrahim/AppData']").contains { $0.message.contains("Wine prefix user folder") })
        #expect(!findings(minimal + "\nnotes: ['saves in drive_c/users/crossover/AppData']").contains { $0.message.contains("Wine prefix user folder") })
    }

    @Test func crossoverWineUserIsNotPersonalData() {
        let yaml = minimal + "\nnotes: ['C:\\users\\crossover\\AppData is the bottle user']"
        #expect(!findings(yaml).contains { $0.message.contains("Windows user profile path") })
    }

    @Test func filenameMustMatchId() {
        #expect(findings(minimal, file: "other.yaml").contains { $0.message == "id 'x' requires the filename x.yaml" })
    }

    @Test func futureMeasurementIsAnError() {
        let yaml = minimal + """

        profiles:
          - { chip: m4-pro, resolution: 2560x1600, preset: medium, verified_on: "2026-09-16", verified_by: "@x" }
        """
        #expect(findings(yaml).contains { $0.message == "verified_on 2026-09-16 is in the future" })
    }

    @Test func staleMeasurementIsAWarning() {
        let yaml = minimal + """

        profiles:
          - { chip: m4-pro, resolution: 2560x1600, preset: medium, verified_on: "2026-01-01", verified_by: "@x" }
        """
        let stale = RecipeVerifier(staleDays: 30, today: pinnedToday).verify(text: yaml, fileName: "x.yaml")
        #expect(stale.contains { $0.severity == .warning && $0.message.contains("days old (threshold 30)") })
    }

    @Test func resolvesDottedPaths() {
        let doc = try! YAMLLoader.load("prefix: { must_stay_enabled: [dcomp] }")
        #expect(RecipeVerifier.resolve("prefix.must_stay_enabled[0]", in: doc)?.string == "dcomp")
        #expect(RecipeVerifier.resolve("prefix.must_stay_enabled[1]", in: doc) == nil)
        #expect(RecipeVerifier.resolve("prefix.nonexistent", in: doc) == nil)
    }
}
