import AmphoraKit
import ArgumentParser
import Foundation

struct Verify: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check recipes against the schema and lint rules.",
        discussion: """
        Reaches the same verdict as tools/validate.py, which amphora-recipes CI runs. \
        With no files given, verifies recipes/*.yaml under the current directory.
        """
    )

    @Argument(help: "Recipe files to verify.")
    var files: [String] = []

    @Option(help: "Warn when a profile's verified_on is older than this many days.")
    var staleDays = 180

    @Flag(help: "Treat warnings as failures.")
    var strict = false

    func run() throws {
        var urls = files.map { URL(fileURLWithPath: $0) }
        if urls.isEmpty {
            let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("recipes")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            urls = names.filter { $0.hasSuffix(".yaml") }.sorted().map { dir.appendingPathComponent($0) }
        }
        guard !urls.isEmpty else {
            print("no recipes given and no recipes/ directory here -- nothing to verify")
            return
        }

        let verifier = RecipeVerifier(staleDays: staleDays)
        var errorCount = 0
        var warningCount = 0
        for url in urls {
            let report = verifier.verify(fileAt: url)
            errorCount += report.errors.count
            warningCount += report.warnings.count
            let mark = !report.errors.isEmpty ? "FAIL" : (!report.warnings.isEmpty ? "WARN" : "ok")
            print("[\(mark)] \(url.relativePath)")
            for f in report.errors { print("    error   \(f.location): \(f.message)") }
            for f in report.warnings { print("    warning \(f.location): \(f.message)") }
        }
        print("\n\(urls.count) recipe(s): \(errorCount) error(s), \(warningCount) warning(s)")

        if errorCount > 0 || (strict && warningCount > 0) {
            throw ExitCode(1)
        }
    }
}
