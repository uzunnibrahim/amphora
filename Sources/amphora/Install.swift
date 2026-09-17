import AmphoraKit
import ArgumentParser
import Foundation

struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a Windows installer you downloaded, inside a bottle.",
        discussion: """
        For a setup file that did not come from a store. The installer opens its own \
        window inside the bottle and you answer it there; Amphora waits for it to finish \
        and reports what it exited with. An .msi goes through Wine's msiexec. Nothing is \
        run silently, and nothing is downloaded on your behalf.
        """
    )

    @Argument(help: "The .exe or .msi you downloaded.")
    var file: String

    @Option(help: "Amphora bottle to install into.")
    var bottle: String

    @Option(name: .customLong("arg"), help: "An argument for the installer, e.g. --arg /S. Repeatable.")
    var arguments: [String] = []

    @Flag(help: "Print what would run without starting anything.")
    var dryRun = false

    func run() throws {
        let chosen = try Stores.bottle(named: bottle)
        let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        do {
            let result = try WindowsProgram.run(URL(fileURLWithPath: file), in: chosen,
                                                arguments: arguments, wait: true, dryRun: dryRun, log: say)
            if let status = result.status, status != 0 { throw ExitCode(1) }
        } catch let error as WindowsProgram.ProgramError {
            say("amphora install: \(error.description)")
            throw ExitCode(1)
        } catch let error as StoreInstaller.StoreError {
            say("amphora install: \(error.description)")
            throw ExitCode(1)
        }
    }
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Start a Windows program that is already in a bottle.",
        discussion: """
        For a program installed from a downloaded setup file rather than through a store, \
        which is why no recipe names it. Amphora starts it and returns; its output goes to \
        a log file in the bottle. With no path, lists the executables the bottle holds.
        """
    )

    @Argument(help: "Windows path or path inside the bottle, e.g. 'C:\\Program Files\\Thing\\thing.exe'. Omit to list what is there.")
    var program: String?

    @Option(help: "Amphora bottle the program is in.")
    var bottle: String

    @Option(name: .customLong("arg"), help: "An argument for the program. Repeatable.")
    var arguments: [String] = []

    @Flag(help: "Print what would run without starting anything.")
    var dryRun = false

    func run() throws {
        let chosen = try Stores.bottle(named: bottle)
        let say: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        guard let program else {
            let programs = WindowsProgram.installedPrograms(in: chosen)
            if programs.isEmpty {
                say("no .exe found under Program Files or the user folders of \"\(chosen.name)\"")
                return
            }
            for url in programs { say(WindowsPath.windowsPath(for: url, prefix: chosen.url) ?? url.path) }
            return
        }
        let url = program.contains(":\\") || program.hasPrefix("\\")
            ? WindowsPath.hostURL(for: program, prefix: chosen.url)
            : URL(fileURLWithPath: program)
        guard let url else {
            throw ValidationError("cannot find \(program) inside \"\(chosen.name)\"")
        }
        do {
            try WindowsProgram.run(url, in: chosen, arguments: arguments, wait: false, dryRun: dryRun, log: say)
        } catch let error as WindowsProgram.ProgramError {
            say("amphora run: \(error.description)")
            throw ExitCode(1)
        } catch let error as StoreInstaller.StoreError {
            say("amphora run: \(error.description)")
            throw ExitCode(1)
        }
    }
}
