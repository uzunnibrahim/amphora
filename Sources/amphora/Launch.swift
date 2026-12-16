import AmphoraKit
import ArgumentParser
import Foundation

struct Launch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start a game the way its recipe says.",
        discussion: """
        Finds the bottle the game is installed in, runs the recipe's launch.pre steps, \
        and starts its target: an executable directly, a Steam game through the bottle's \
        own Steam client, which is the only way to hand a game arguments, or a store URL \
        through the command that store's client registered in the prefix. CrossOver \
        bottles are launched without opening the CrossOver app. Launch never changes the \
        bottle -- no registry key, DLL override or file is written -- so a recipe that \
        needs those wants `amphora apply` first. Use --dry-run to see every step.
        """
    )

    @Argument(help: "Recipe id (e.g. the-witcher-3-wild-hunt) or path to a recipe file.")
    var recipe: String

    @Option(help: "Bottle to use when the game is installed in more than one.")
    var bottle: String?

    @Flag(help: "Print every step and command without running anything.")
    var dryRun = false

    @Flag(name: .customLong("hud"), help: "Turn on Apple's Metal Performance HUD (MTL_HUD_ENABLED=1) for this launch.")
    var metalHUD = false

    @Option(help: "Write CrossOver's debug log to this file. Large: tens of MB per minute.")
    var cxLog: String?

    @Option(help: "Seconds to watch for the game's main process after starting it.")
    var watch = 300

    @Option(help: "Directory of recipes, for resolving a recipe id.")
    var recipesDir: String?

    @Option(help: "CrossOver bottles directory.")
    var bottlesDir: String?

    func run() throws {
        let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        let url = try resolveRecipe()

        let report = RecipeVerifier().verify(fileAt: url)
        guard report.errors.isEmpty else {
            say("amphora launch: \(url.lastPathComponent) does not verify; run `amphora verify` on it")
            for f in report.errors { say("    error   \(f.location): \(f.message)") }
            throw ExitCode(1)
        }

        let plan: LaunchPlan
        do {
            plan = try LaunchPlan.make(
                recipe: try YAMLLoader.load(contentsOf: url),
                engines: EngineProbe.probe(),
                bottles: bottlesDir.map { BottleScanner.scan(root: URL(fileURLWithPath: $0)) } ?? BottleScanner.scanAll(),
                system: .probe(),
                bottleName: bottle
            )
        } catch let error as LaunchPlan.LaunchError {
            say("amphora launch: \(error.description)")
            throw ExitCode(1)
        }

        var options = Launcher.Options()
        options.dryRun = dryRun
        options.metalHUD = metalHUD
        options.cxLog = cxLog
        options.watchSeconds = watch

        do {
            if case .mainProcessNotSeen = try Launcher(plan: plan, options: options, log: say).run() {
                throw ExitCode(2)
            }
        } catch let error as LaunchPlan.LaunchError {
            say("amphora launch: \(error.description)")
            throw ExitCode(1)
        }
    }

    private func resolveRecipe() throws -> URL {
        if FileManager.default.fileExists(atPath: recipe) {
            return URL(fileURLWithPath: recipe)
        }
        // The recipes Amphora itself keeps: the ones the app ships with and the
        // ones exported on this Mac. A Desktop shortcut names a recipe by id
        // alone, and the app picked that id from here.
        func known() -> URL? {
            recipesDir == nil ? RecipeLibrary.all().first { $0.id == recipe }?.url : nil
        }
        guard let dir = recipesDir.map({ URL(fileURLWithPath: $0) }) ?? Doctor.discoverRecipesDirectory() else {
            if let url = known() { return url }
            throw ValidationError("no recipe file '\(recipe)' and no recipes directory found; pass --recipes-dir")
        }
        let url = dir.appendingPathComponent("\(recipe).yaml")
        guard FileManager.default.fileExists(atPath: url.path) else {
            if let url = known() { return url }
            throw ValidationError("no recipe '\(recipe)' in \(dir.path)")
        }
        return url
    }
}
