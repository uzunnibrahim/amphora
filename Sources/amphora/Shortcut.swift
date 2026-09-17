import AmphoraKit
import ArgumentParser
import Foundation

struct Shortcut: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Put a game on the Desktop.",
        discussion: """
        Writes a small application beside your other Desktop icons that starts the game the way \
        `amphora launch` does, carrying the game's own store artwork as its icon. It holds no copy \
        of Amphora and no game data: deleting it changes nothing else.
        """
    )

    @Argument(help: "Game name or Steam appid. Omit to list what is installed.")
    var game: String?

    @Option(help: "Amphora bottle the game is in. Defaults to the one that holds it.")
    var bottle: String?

    @Option(help: "Directory to write the shortcut into. Defaults to your Desktop.")
    var desktop: String?

    @Option(help: "Directory of recipes to resolve the game's recipe in.")
    var recipesDir: String?

    func run() throws {
        let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        let bottles = try self.bottle.map { [try Stores.bottle(named: $0)] } ?? BottleScanner.scanAmphora()
        let found = bottles.flatMap { bottle in bottle.games.map { (bottle: bottle, game: $0) } }
        guard let game else {
            if found.isEmpty { say("no games in any Amphora bottle") }
            for one in found { say("\(one.game.name)  [\(one.bottle.name)]") }
            return
        }
        let needle = game.lowercased()
        guard let chosen = found.first(where: {
            $0.game.name.lowercased() == needle
                || $0.game.steamAppID.map(String.init) == game
                || $0.game.name.lowercased().contains(needle)
        }) else {
            throw ValidationError("no game matching '\(game)' in \(bottles.map { "\"\($0.name)\"" }.joined(separator: ", "))")
        }

        let recipes = recipesDir.map { RecipeLibrary.all(builtIn: URL(fileURLWithPath: $0)) }
            ?? RecipeLibrary.all()
        let recipe = recipes.first { $0.matches(chosen.game) }
        let settings = GameSettingsStore.settings(for: chosen.game, in: GameSettingsStore.load(),
                                                  recipeDefault: recipe?.steamLaunch?.arguments)
        let arguments: [String]
        if let recipe {
            arguments = ["launch", recipe.id, "--bottle", chosen.bottle.name]
        } else if let appID = chosen.game.steamAppID {
            arguments = ["stores", "open", "steam", "--bottle", chosen.bottle.name, "--",
                         "-applaunch", String(appID)] + settings.launchArguments
        } else {
            throw ValidationError("\(chosen.game.name) has no recipe yet, and only a Steam game can be started without one")
        }

        let art = GameArt.artOnDisk(for: chosen.game, bottles: bottles)
        let icon = try? GameIcon.makeICNS(from: art, name: chosen.game.name, into: AmphoraPaths.artwork)
        if icon == nil { say("note     no artwork for this game yet; the shortcut gets a plain icon") }
        do {
            _ = try DesktopShortcut.make(
                name: chosen.game.name, arguments: arguments,
                amphoraApp: DesktopShortcut.installedApp(), icon: icon,
                desktop: desktop.map { URL(fileURLWithPath: $0) } ?? DesktopShortcut.desktop,
                log: say)
        } catch let error as DesktopShortcut.ShortcutError {
            say("amphora shortcut: \(error.description)")
            throw ExitCode(1)
        }
    }
}
