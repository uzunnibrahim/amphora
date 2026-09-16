import AmphoraKit
import ArgumentParser
import Foundation

struct Bottles: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List bottles and create new ones.",
        subcommands: [List.self, Create.self, Graphics.self, Isolate.self, Remove.self],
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
                if !b.linkedHomeFolders.isEmpty {
                    print("  ! \(b.linkedHomeFolders.joined(separator: ", ")) linked to your Mac's folders; run: amphora bottles isolate \"\(b.name)\"")
                }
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
            discussion: """
            Runs wineboot with Wine Mono and Gecko prompts disabled, keeps the bottle's user folders \
            inside it, and installs Wine Mono from the engine's own copy when it ships one. Bottles \
            live under ~/Library/Application Support/Amphora/Bottles.
            """
        )

        @Argument(help: "Bottle name.")
        var name: String

        @Option(help: "Installed engine id or backend, e.g. wine-staging-11.17 or wine-staging. Defaults to the newest installed engine that is not a beta.")
        var engine: String?

        @Flag(help: "Show what would run, without creating anything.")
        var dryRun = false

        func run() throws {
            let installed = EngineReceipt.installed()
            let stable = installed.filter { !$0.receipt.isPrerelease }
            let chosen: (receipt: EngineReceipt, directory: URL)?
            if let spec = engine {
                let exact = installed.first { $0.receipt.id == spec }
                let byBackend = stable.first { $0.receipt.backend == spec } ?? installed.first { $0.receipt.backend == spec }
                chosen = exact ?? byBackend
            } else {
                chosen = stable.first ?? installed.first
            }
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

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete an Amphora bottle and everything inside it.",
            discussion: """
            A bottle holds its own Windows, its store clients and its games, so deleting it \
            deletes those too. What is inside is printed first, and a bottle that holds a game \
            or a client is only deleted with --yes. CrossOver bottles are never touched.
            """
        )

        @Argument(help: "Amphora bottle to delete.")
        var bottle: String

        @Flag(help: "Delete it even though it holds games or store clients.")
        var yes = false

        @Flag(help: "Print what is inside without deleting anything.")
        var dryRun = false

        func run() throws {
            let chosen = try Stores.bottle(named: bottle)
            let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            do {
                try BottleManager.remove(chosen, confirmed: yes, dryRun: dryRun, log: say)
            } catch let error as BottleManager.BottleError {
                say("amphora bottles remove: \(error.description)")
                throw ExitCode(1)
            }
        }
    }

    struct Isolate: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Keep bottles' Desktop, Documents and other user folders inside the bottle.",
            discussion: """
            Wine links a prefix's Desktop, Documents, Downloads, Music, Pictures and Videos to the \
            folders in your home, so installers put shortcuts on your Mac's desktop and games save \
            into ~/Documents. This replaces each such link with an empty folder inside the bottle; \
            nothing in your Mac's folders is moved or deleted. Amphora already does this when it \
            creates a bottle and before it installs or opens a store.
            """
        )

        @Argument(help: "Amphora bottle names. Every Amphora bottle when omitted.")
        var bottles: [String] = []

        @Flag(help: "Show which links would be replaced, without changing anything.")
        var dryRun = false

        func run() throws {
            let chosen = try bottles.isEmpty ? BottleScanner.scanAmphora() : bottles.map { try Stores.bottle(named: $0) }
            if chosen.isEmpty {
                print("No Amphora bottles.")
                return
            }
            let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            for bottle in chosen {
                say("bottle   \(bottle.name)")
                do {
                    if try HomeIsolation.isolate(prefix: bottle.url, dryRun: dryRun, log: say).isEmpty {
                        say("         user folders are already inside the bottle")
                    }
                } catch let error as HomeIsolation.IsolationError {
                    say("amphora bottles isolate: \(error.description)")
                    throw ExitCode(1)
                }
            }
        }
    }
}
