import AmphoraKit
import ArgumentParser
import Foundation

struct Apply: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Apply a recipe to an Amphora bottle.",
        discussion: """
        Writes what the recipe describes: registry entries, DLL overrides, the graphics \
        stack, artifacts verified by sha256, and named values in the game's own JSON \
        config. Whatever it replaces is kept beside it. --dry-run prints every step and \
        changes nothing. CrossOver bottles are never written to.
        """
    )

    @Argument(help: "Recipe id or path to a .yaml file.")
    var recipe: String

    @Option(help: "Amphora bottle to write to. Defaults to the bottle the game is installed in.")
    var bottle: String?

    @Option(help: "Directory to resolve a recipe id in. Defaults to $AMPHORA_RECIPES, the recipes inside Amphora.app, or the recipes folder of the binary's checkout.")
    var recipesDir: String?

    @Flag(help: "Print every step without changing anything.")
    var dryRun = false

    @Flag(help: "Put back what this recipe replaced, from what apply wrote down when it made the change.")
    var undo = false

    func run() throws {
        let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        // Undo reads what apply wrote down and puts it back; it has no way to
        // only say what it would do, so the pair must not pass for a rehearsal.
        if undo && dryRun {
            throw ValidationError("--undo cannot be combined with --dry-run: undo has no dry run")
        }
        let url = try recipeURL()
        if undo {
            guard let document = try? YAMLLoader.load(contentsOf: url), let id = document["id"]?.string else {
                throw ValidationError("cannot read \(url.path)")
            }
            let bottles = BottleScanner.scanAmphora()
            let chosen = try bottle.map { try Stores.bottle(named: $0) }
                ?? bottles.first { AppliedRecipe.all(in: $0)[id] != nil }
            guard let chosen else {
                throw ValidationError("no Amphora bottle has \(id) applied; pass --bottle to name one")
            }
            do {
                let undone = try RecipeApplier.undo(recipeID: id, bottle: chosen,
                                                    engine: try StoreInstaller.engine(for: chosen), log: say)
                say("undone   \(undone) change(s) in \"\(chosen.name)\"")
            } catch let error as RecipeApplier.ApplyError {
                say("amphora apply --undo: \(error.description)")
                throw ExitCode(1)
            }
            return
        }

        let report = RecipeVerifier().verify(fileAt: url)
        guard report.errors.isEmpty else {
            say("amphora apply: \(url.lastPathComponent) does not verify, so it will not be applied:")
            for finding in report.errors { say("    error   \(finding.location): \(finding.message)") }
            throw ExitCode(1)
        }
        guard let doc = try? YAMLLoader.load(contentsOf: url) else {
            throw ValidationError("cannot read \(url.path)")
        }

        let bottles = BottleScanner.scanAmphora()
        let (chosen, game) = try target(doc: doc, bottles: bottles)
        let engine = try StoreInstaller.engine(for: chosen)

        do {
            let plan = try RecipeApplier.plan(recipe: doc, bottle: chosen, engine: engine,
                                              game: game, system: .probe())
            say("recipe   \(plan.recipeID)")
            say("bottle   \(plan.bottleName) (\(plan.engineID))")
            if let game { say("game     \(game.name) at \(game.installWindowsPath ?? "?")") }
            for note in plan.notes { say("note     \(note)") }
            if plan.changes.isEmpty { say("nothing  this recipe changes nothing in this bottle") }

            if dryRun {
                for action in plan.actions { say("would    \(describe(action))") }
                say("dry run  nothing was changed")
                return
            }
            let applied = try RecipeApplier.apply(plan, bottle: chosen, engine: engine, log: say)
            say("applied  \(applied) change(s) to \"\(plan.bottleName)\"")
        } catch let error as RecipeApplier.ApplyError {
            say("amphora apply: \(error.description)")
            throw ExitCode(1)
        }
    }

    private func describe(_ action: ApplyPlan.Action) -> String {
        switch action {
        case .registry(let key, let name, let value, let type):
            return "write \(key)\\\(name) = \(value.isEmpty ? "(empty)" : value) [\(type)]"
        case .dllOverrides(let key, let values):
            return "write \(key): " + values.keys.sorted().map { "\($0)=\(values[$0]!.isEmpty ? "disabled" : values[$0]!)" }.joined(separator: ", ")
        case .windowsVersion(let version):
            return "make the bottle report \(version.name)"
        case .environment(let values):
            return "keep in the bottle: " + values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: " ")
        case .placeDXVK:
            return "place the engine's DXVK in the bottle"
        case .artifact(let artifact):
            return "download \(artifact.url.absoluteString), check sha256, install to \(artifact.installTo)"
        case .gameFile(let edit):
            return "set \(edit.pointer) to \"\(edit.to)\" in \(edit.path)"
        case .skipped(let what, let reason):
            return "skip \(what): \(reason)"
        }
    }

    /// A path if it looks like one, otherwise `<id>.yaml` in the recipes directory.
    private func recipeURL() throws -> URL {
        let fm = FileManager.default
        if recipe.hasSuffix(".yaml") || recipe.contains("/") {
            let url = URL(fileURLWithPath: recipe)
            guard fm.fileExists(atPath: url.path) else { throw ValidationError("no recipe file at \(recipe)") }
            return url
        }
        guard let directory = recipesDir.map({ URL(fileURLWithPath: $0) }) ?? Doctor.discoverRecipesDirectory() else {
            throw ValidationError("no recipes directory found; pass --recipes-dir or a path to the file")
        }
        let url = directory.appendingPathComponent("\(recipe).yaml")
        guard fm.fileExists(atPath: url.path) else {
            throw ValidationError("no recipe \(recipe).yaml in \(directory.path)")
        }
        return url
    }

    /// The bottle to write to, and the game inside it when the recipe's stores
    /// name one that is installed.
    private func target(doc: JSONValue, bottles: [Bottle]) throws -> (Bottle, InstalledGame?) {
        let stores = doc["game"]?["stores"]?.array ?? []
        let appids = Set(stores.compactMap { $0["steam_appid"]?.intValue })
        let epicNames = Set(stores.compactMap { $0["epic_app_name"]?.string })
        let placements: [(Bottle, InstalledGame)] = bottles.flatMap { bottle in
            bottle.games.filter { game in
                (game.steamAppID.map(appids.contains) ?? false) || (game.epicAppName.map(epicNames.contains) ?? false)
            }.map { (bottle, $0) }
        }

        if let name = bottle {
            let chosen = try Stores.bottle(named: name)
            return (chosen, placements.first { $0.0.name == name }?.1)
        }
        guard !placements.isEmpty else {
            throw ValidationError("the game is not installed in any Amphora bottle; pass --bottle to apply anyway")
        }
        guard placements.count == 1 else {
            let names = placements.map { "\"\($0.0.name)\"" }.joined(separator: ", ")
            throw ValidationError("the game is installed in several bottles (\(names)); pass --bottle")
        }
        return (placements[0].0, placements[0].1)
    }
}
