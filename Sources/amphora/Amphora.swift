import AmphoraKit
import ArgumentParser

@main
struct Amphora: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "amphora",
        abstract: "Recipes for running Windows games on Apple Silicon Macs.",
        discussion: """
        This build inspects, verifies and launches; it changes no bottle and no \
        setting on your Mac. apply, export and engines come after the recipes they \
        act on have been verified by running the games (Phase 0).

        With no subcommand, runs doctor.
        """,
        version: AmphoraVersion.current,
        subcommands: [Doctor.self, Verify.self, Launch.self, Engines.self, Bottles.self, Stores.self, Monitor.self],
        // Double-clicking the binary in Finder runs it with no arguments. Showing
        // usage and exiting reads as "it does not work", so run doctor instead.
        defaultSubcommand: Doctor.self
    )
}
