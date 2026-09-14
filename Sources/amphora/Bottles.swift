import AmphoraKit
import ArgumentParser
import Foundation

struct Bottles: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List bottles and create new ones.",
        subcommands: [List.self, Create.self, Graphics.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show CrossOver bottles and Amphora's own.")

        func run() throws {
            let bottles = BottleScanner.scanAll()
            if bottles.isEmpty {
                print("No bottles. Create one with: amphora bottles create <name>")
                return
            }
            for b in bottles {
                let origin = b.kind == .amphora ? "Amphora, engine \(b.engineID ?? "?")" : "CrossOver, template \(b.template ?? "?")"
                print("\(b.name)  (\(origin))  \(ReportRenderer.tilde(b.url.path))")
                for g in b.games {
                    let id = g.steamAppID.map { "appid \($0)" } ?? g.epicAppName ?? ""
                    print("  - \(g.name) [\(g.store.rawValue) \(id)]\(g.downloadIncomplete ? " (download incomplete)" : "")")
                }
            }
        }
    }

    struct Graphics: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make executables in an Amphora bottle use DXVK.",
            discussion: """
            Places the engine's DXVK in the bottle if needed and writes per-app DLL overrides \
            for each executable. For games Wine would otherwise run on wined3d, which cannot \
            create a D3D11 device on current macOS. D3D12 is not covered: DXVK has none.
            """
        )

        @Argument(help: "Amphora bottle name.")
        var bottle: String

        @Option(name: .customLong("exe"), help: "Executable file name, e.g. witcher3.exe. Repeatable.")
        var executables: [String]

        func run() throws {
            guard !executables.isEmpty,
                  executables.allSatisfy({ $0.lowercased().hasSuffix(".exe") && !$0.contains("/") && !$0.contains("\\") }) else {
                throw ValidationError("give one or more --exe values as bare file names ending in .exe")
            }
            let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            do {
                try StoreInstaller.applyDXVK(executables: executables, in: try Stores.bottle(named: bottle), log: say)
            } catch let error as StoreInstaller.StoreError {
                say("amphora bottles graphics: \(error.description)")
                throw ExitCode(1)
            } catch let error as GraphicsLayers.LayerError {
                say("amphora bottles graphics: \(error.description)")
                throw ExitCode(1)
            }
        }
    }

    struct Create: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a Wine prefix with an engine Amphora installed.",
            discussion: "Runs wineboot with Wine Mono and Gecko prompts disabled. Bottles live under ~/Library/Application Support/Amphora/Bottles."
        )

        @Argument(help: "Bottle name.")
        var name: String

        @Option(help: "Installed engine id or backend, e.g. wine-staging-11.17 or wine-staging. Defaults to the newest installed engine.")
        var engine: String?

        @Flag(help: "Show what would run, without creating anything.")
        var dryRun = false

        func run() throws {
            let installed = EngineReceipt.installed()
            let chosen = engine.map { spec in installed.first { $0.receipt.id == spec || $0.receipt.backend == spec } } ?? installed.first
            guard let chosen else {
                throw ValidationError(installed.isEmpty
                    ? "no engine installed; run `amphora engines install wine-staging` first"
                    : "no installed engine matches '\(engine ?? "")'; installed: \(installed.map(\.receipt.id).joined(separator: ", "))")
            }
            let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            do {
                try BottleManager.create(name: name, engine: chosen, dryRun: dryRun, log: say)
            } catch let error as BottleManager.BottleError {
                say("amphora bottles create: \(error.description)")
                throw ExitCode(1)
            }
        }
    }
}
