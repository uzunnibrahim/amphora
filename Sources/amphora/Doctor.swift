import AmphoraKit
import ArgumentParser
import Foundation

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Inspect this Mac: Rosetta 2, engines, graphics stacks, bottles, installed games.",
        discussion: """
        Read-only. Given recipes, also reports whether each one's requirements are met \
        here and which of its conditional steps would apply on this machine. Exits \
        non-zero only for problems that block every game, such as a missing Rosetta 2.
        """
    )

    enum Format: String, ExpressibleByArgument, CaseIterable {
        case text
        case markdown
    }

    @Option(help: "Output format.")
    var format: Format = .text

    @Option(help: "Write the report to this file instead of standard output.")
    var output: String?

    @Option(help: "Directory of recipes to check this machine against. Defaults to $AMPHORA_RECIPES, the recipes inside Amphora.app, or the recipes folder of the binary's checkout.")
    var recipesDir: String?

    @Option(name: .customLong("recipe"), help: "A recipe file to check against. Repeatable.")
    var recipeFiles: [String] = []

    @Option(help: "CrossOver bottles directory.")
    var bottlesDir: String?

    @Flag(help: "Also list test versions of engines: betas, ones carrying an experimental layer, and Wine's own branches.")
    var betas = false

    func run() throws {
        var recipes = recipeFiles.map { URL(fileURLWithPath: $0) }
        let recipesDir = self.recipesDir ?? (recipeFiles.isEmpty ? Self.discoverRecipesDirectory()?.path : nil)
        if let recipesDir {
            let dir = URL(fileURLWithPath: recipesDir)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                throw ValidationError("cannot read recipes directory \(recipesDir)")
            }
            recipes += names.filter { $0.hasSuffix(".yaml") }.sorted().map { dir.appendingPathComponent($0) }
        }

        let report = DoctorReport.build(
            system: .probe(),
            engines: EngineProbe.probe(),
            bottles: bottlesDir.map { BottleScanner.scan(root: URL(fileURLWithPath: $0)) } ?? BottleScanner.scanAll(),
            recipeFiles: recipes,
            showBetas: betas
        )
        let rendered = format == .markdown ? ReportRenderer.markdown(report) : ReportRenderer.text(report)

        if let output {
            try rendered.write(toFile: output, atomically: true, encoding: .utf8)
            print("wrote \(output)")
        } else {
            print(rendered, terminator: "")
        }

        if report.hasBlockingProblem {
            throw ExitCode(1)
        }
    }

    /// Where recipes are when none were named; see ``RecipeLibrary``.
    static func discoverRecipesDirectory() -> URL? { RecipeLibrary.directory() }
}
