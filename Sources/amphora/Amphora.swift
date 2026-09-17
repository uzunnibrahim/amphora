import AmphoraKit
import ArgumentParser

@main
struct Amphora: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "amphora",
        abstract: "Recipes for running Windows games on Apple Silicon Macs.",
        discussion: """
        Installs engines, creates bottles, puts the official store clients in them, \
        applies recipes, launches games, and writes a recipe back out of a bottle where \
        one already works. It writes only inside its own bottles under \
        ~/Library/Application Support/Amphora; CrossOver bottles are read, never changed.

        With no subcommand, runs doctor.
        """,
        version: AmphoraVersion.current,
        subcommands: [Doctor.self, Verify.self, Apply.self, Export.self, Launch.self,
                      Engines.self, Bottles.self, Stores.self, Install.self, Run.self,
                      Shortcut.self, Monitor.self],
        // Double-clicking the binary in Finder runs it with no arguments. Showing
        // usage and exiting reads as "it does not work", so run doctor instead.
        defaultSubcommand: Doctor.self
    )
}
