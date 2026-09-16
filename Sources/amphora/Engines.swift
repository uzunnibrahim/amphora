import AmphoraKit
import ArgumentParser
import Foundation

struct Engines: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List and install Wine engines.",
        subcommands: [List.self, Install.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show installed engines and the builds Amphora can install.")

        @Flag(help: "Also show betas and engines carrying an experimental layer.")
        var betas = false

        func run() throws {
            let all = EngineProbe.probe()
            let installed = betas ? all : all.filter { !$0.isBeta }
            print("Installed")
            if installed.isEmpty { print("  none") }
            for e in installed {
                let version = e.engineVersion ?? e.bundleVersion ?? "version unknown"
                print("  \(e.name)  [\(e.backend)]  \(version)  \(ReportRenderer.tilde(e.appURL.path))\(e.wineBinary == nil ? "  (wine binary missing)" : "")")
            }
            let hiddenInstalled = all.count - installed.count
            if hiddenInstalled > 0 { print("  (\(hidden(hiddenInstalled)))") }
            print("")
            print("Available to install (sha256-pinned)")
            let ids = Set(EngineReceipt.installed().map(\.receipt.id))
            let offered = betas ? EngineCatalog.pinned : EngineCatalog.pinned.filter { !$0.prerelease }
            for r in offered {
                print("  \(r.backend)@\(r.version)  \(r.size / 1_000_000) MB\(r.prerelease ? "  beta" : "")\(ids.contains(r.id) ? "  (installed)" : "")")
            }
            let hiddenOffered = EngineCatalog.pinned.count - offered.count
            if hiddenOffered > 0 { print("  (\(hidden(hiddenOffered)))") }
            print("")
            print(EngineCatalog.gptkGuidance)
        }

        private func hidden(_ count: Int) -> String {
            count == 1 ? "1 beta hidden; --betas shows it" : "\(count) betas hidden; --betas shows them"
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download, verify and install a Wine build.",
            discussion: "The archive is refused unless its sha256 matches the pinned value. Installs under ~/Library/Application Support/Amphora/Engines."
        )

        @Argument(help: "Engine to install, e.g. wine-staging or wine-staging@11.17.")
        var engine: String

        @Flag(help: "Show what would be downloaded and where, without downloading.")
        var dryRun = false

        func run() throws {
            guard let release = EngineCatalog.release(for: engine) else {
                let known = EngineCatalog.pinned.map { "\($0.backend)@\($0.version)" }.joined(separator: ", ")
                throw ValidationError("unknown engine '\(engine)'. Available: \(known)")
            }
            let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
            do {
                try EngineInstaller(release: release).install(dryRun: dryRun, log: say)
            } catch let error as EngineInstaller.InstallError {
                say("amphora engines install: \(error.description)")
                throw ExitCode(1)
            }
        }
    }
}
