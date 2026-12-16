import AmphoraKit
import ArgumentParser
import Foundation

struct Export: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Write a recipe from a bottle where the game already works.",
        discussion: """
        Reads the bottle: the engine it was created with, the DLL overrides in its registry \
        that belong to the game's own executables, the graphics stack in its system32, and \
        any value in the game's config that differs from the backup beside it. What cannot \
        be proven by reading goes into unverified[], and the result is checked against the \
        schema and the lint rules before it is printed. Run the game from the recipe, then \
        record what that run proved.
        """
    )

    @Option(help: "Amphora bottle to read.")
    var bottle: String

    @Option(help: "Game name or Steam appid, when the bottle holds more than one.")
    var game: String?

    @Option(help: "Recipe id. Defaults to a slug of the game's name.")
    var id: String?

    @Option(help: "Write the recipe to this file or directory instead of standard output.")
    var output: String?

    func run() throws {
        let note: @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
        let chosen = try Stores.bottle(named: bottle)
        let engine = try StoreInstaller.engine(for: chosen)
        let game = try pick(from: chosen)
        let settings = GameSettingsStore.settings(for: game, in: GameSettingsStore.load())

        do {
            let export = try RecipeExporter.export(bottle: chosen, engine: engine.receipt,
                                                   engineDirectory: engine.directory, game: game,
                                                   id: id, launchArguments: settings.launchArguments)
            for finding in export.findings { note("read     \(finding)") }
            if let output {
                let url = URL(fileURLWithPath: output)
                var isDirectory: ObjCBool = false
                let destination = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
                    ? url.appendingPathComponent("\(export.id).yaml")
                    : url
                try export.yaml.write(to: destination, atomically: true, encoding: .utf8)
                note("wrote    \(destination.path)")
                // The recipes folder requires <id>.yaml, and `verify` fails a file
                // that breaks it -- which a named --output easily does.
                if destination.lastPathComponent != "\(export.id).yaml" {
                    note("note     the recipes folder wants this file called \(export.id).yaml; verify fails it under any other name")
                }
            } else {
                FileHandle.standardOutput.write(Data(export.yaml.utf8))
            }
        } catch let error as RecipeExporter.ExportError {
            note("amphora export: \(error.description)")
            throw ExitCode(1)
        } catch let error as StoreInstaller.StoreError {
            note("amphora export: \(error.description)")
            throw ExitCode(1)
        }
    }

    private func pick(from bottle: Bottle) throws -> InstalledGame {
        let games = bottle.games
        guard !games.isEmpty else {
            throw ValidationError("bottle \"\(bottle.name)\" has no games Amphora can see")
        }
        guard let wanted = game else {
            guard games.count == 1 else {
                throw ValidationError("bottle \"\(bottle.name)\" holds \(games.count) games (\(games.map(\.name).joined(separator: ", "))); pass --game")
            }
            return games[0]
        }
        let matches = games.filter { candidate in
            candidate.steamAppID.map(String.init) == wanted || candidate.epicAppName == wanted
                || candidate.name.lowercased().contains(wanted.lowercased())
        }
        guard matches.count == 1, let first = matches.first else {
            throw ValidationError(matches.isEmpty
                ? "no game in \"\(bottle.name)\" matches '\(wanted)'"
                : "'\(wanted)' matches \(matches.count) games; use the Steam appid")
        }
        return first
    }
}
