import AmphoraKit
import ArgumentParser
import Foundation

struct Stores: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install and open store clients (Steam, Epic) inside Amphora bottles.",
        discussion: """
        Amphora installs the store's official Windows client. You sign in there and \
        download your games the way the store intends; Amphora never downloads game \
        files or stores your passwords.
        """,
        subcommands: [List.self, Install.self, Open.self, Diagnose.self],
        defaultSubcommand: List.self
    )

    static func bottle(named name: String) throws -> Bottle {
        let bottles = BottleScanner.scanAmphora()
        guard let bottle = bottles.first(where: { $0.name == name }) else {
            let known = bottles.map { "\"\($0.name)\"" }.joined(separator: ", ")
            throw ValidationError("no Amphora bottle named \"\(name)\"\(known.isEmpty ? "; create one with `amphora bottles create`" : ". Bottles: \(known)")")
        }
        return bottle
    }

    static func store(_ id: String) throws -> StoreClient {
        guard let store = StoreClient.named(id) else {
            throw ValidationError("unknown store '\(id)'. Stores: \(StoreClient.all.map(\.id).joined(separator: ", "))")
        }
        return store
    }

    static let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show which store clients each Amphora bottle has.")

        func run() throws {
            let bottles = BottleScanner.scanAmphora()
            if bottles.isEmpty { print("No Amphora bottles. Create one with: amphora bottles create <name>") }
            for b in bottles {
                print("\(b.name)")
                for store in StoreClient.all {
                    print("  \(store.displayName): \(StoreInstaller.installedClient(store, in: b) ?? "not installed")")
                }
            }
        }
    }

    struct Diagnose: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Say where a store client stopped in a bottle.",
            discussion: """
            Reads what the client left behind -- its own log, the Epic Online Services \
            installer's log, the bottle's registry, and whether a sign-in is remembered -- \
            and reports each step it can see. Starts nothing and changes nothing. Exits \
            non-zero when something is missing rather than merely unfinished.
            """
        )

        @Argument(help: "steam, epic or ubisoft.")
        var store: String

        @Option(help: "Amphora bottle to look in.")
        var bottle: String

        func run() throws {
            let client = try Stores.store(store)
            let chosen = try Stores.bottle(named: bottle)
            let checks = LauncherDiagnosis.checks(for: client, in: chosen)
            Stores.say("\(client.displayName) in \"\(chosen.name)\"")
            for check in checks {
                let tag = "[\(check.status.rawValue)]".padding(toLength: 10, withPad: " ", startingAt: 0)
                Stores.say("  \(tag) \(check.title): \(ReportRenderer.tilde(check.detail))")
                if let fix = check.fix { Stores.say("             fix: \(fix)") }
            }
            if checks.contains(where: { $0.status == .missing }) { throw ExitCode(1) }
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download a store's official installer and run it in a bottle.")

        @Argument(help: "steam, epic or ubisoft.")
        var store: String

        @Option(help: "Amphora bottle to install into.")
        var bottle: String

        @Flag(help: "Show what would be downloaded and run, without doing it.")
        var dryRun = false

        func run() throws {
            do {
                try StoreInstaller.install(try Stores.store(store), into: try Stores.bottle(named: bottle), dryRun: dryRun, log: Stores.say)
            } catch let error as StoreInstaller.StoreError {
                Stores.say("amphora stores install: \(error.description)")
                throw ExitCode(1)
            }
        }
    }

    struct Open: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start a store client so you can sign in and download games.")

        @Argument(help: "steam, epic or ubisoft.")
        var store: String

        @Option(help: "Amphora bottle the client is installed in.")
        var bottle: String

        @Option(name: .customLong("env"), help: "Environment variable for the client, as KEY=VALUE. Repeatable. Wins over launcher fixes.")
        var environment: [String] = []

        @Flag(help: "Skip the launcher fixes: DXVK in the bottle, per-app overrides and the CEF environment.")
        var noLauncherFixes = false

        @Flag(help: "Apply the launcher fixes to the bottle and stop before starting the client.")
        var prepareOnly = false

        @Argument(parsing: .postTerminator, help: "Extra arguments for the client, after --.")
        var clientArguments: [String] = []

        func run() throws {
            var extra: [String: String] = [:]
            for pair in environment {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, parts[0].range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                    throw ValidationError("--env expects KEY=VALUE, got '\(pair)'")
                }
                extra[parts[0]] = parts[1]
            }
            do {
                try StoreInstaller.open(try Stores.store(store), in: try Stores.bottle(named: bottle),
                                        arguments: clientArguments, environment: extra,
                                        launcherFixes: !noLauncherFixes, prepareOnly: prepareOnly, log: Stores.say)
            } catch let error as StoreInstaller.StoreError {
                Stores.say("amphora stores open: \(error.description)")
                throw ExitCode(1)
            }
        }
    }
}
