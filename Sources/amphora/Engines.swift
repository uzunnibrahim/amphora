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

        func run() throws {
            let installed = EngineProbe.probe()
            print("Installed")
            if installed.isEmpty { print("  none") }
            for e in installed {
                let version = e.engineVersion ?? e.bundleVersion ?? "version unknown"
                print("  \(e.name)  [\(e.backend)]  \(version)  \(ReportRenderer.tilde(e.appURL.path))\(e.wineBinary == nil ? "  (wine binary missing)" : "")")
            }
            print("")
            print("Available to install (sha256-pinned)")
            let ids = Set(EngineReceipt.installed().map(\.receipt.id))
            for r in EngineCatalog.pinned {
                print("  \(r.backend)@\(r.version)  \(r.size / 1_000_000) MB\(r.prerelease ? "  beta" : "")\(ids.contains(r.id) ? "  (installed)" : "")")
            }
            print("")
            print(EngineCatalog.gptkGuidance)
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
