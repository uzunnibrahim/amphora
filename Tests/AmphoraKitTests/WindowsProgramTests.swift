import Foundation
import Testing
@testable import AmphoraKit

@Suite("A program you downloaded")
struct WindowsProgramTests {
    private let fm = FileManager.default

    private func bottle(kind: Bottle.Kind = .amphora) throws -> Bottle {
        let url = fm.temporaryDirectory.appendingPathComponent("amphora-prog-\(UUID().uuidString)/Games")
        try fm.createDirectory(at: url.appendingPathComponent("drive_c/Program Files/Thing"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: url.appendingPathComponent("drive_c/windows/system32"),
                               withIntermediateDirectories: true)
        fm.createFile(atPath: url.appendingPathComponent("drive_c/Program Files/Thing/thing.exe").path, contents: Data())
        fm.createFile(atPath: url.appendingPathComponent("drive_c/windows/system32/notepad.exe").path, contents: Data())
        return Bottle(name: "Games", url: url, template: nil, version: nil, wineArch: nil,
                      environment: [:], games: [], kind: kind, engineID: "whiskywine-3.1.1")
    }

    /// The three refusals that happen before an engine is even looked up: a
    /// bottle Amphora does not own, a file that is not a Windows program, and a
    /// path with nothing at it.
    @Test func refusesWhatItShouldBeforeStartingAnything() throws {
        let theirs = try bottle(kind: .crossover)
        defer { try? fm.removeItem(at: theirs.url.deletingLastPathComponent()) }
        let setup = theirs.url.appendingPathComponent("setup.exe")
        fm.createFile(atPath: setup.path, contents: Data())

        #expect(throws: WindowsProgram.ProgramError.self) {
            try WindowsProgram.run(setup, in: theirs, wait: true, dryRun: true, log: { _ in })
        }

        let mine = try bottle()
        defer { try? fm.removeItem(at: mine.url.deletingLastPathComponent()) }
        let readme = mine.url.appendingPathComponent("readme.txt")
        fm.createFile(atPath: readme.path, contents: Data())
        #expect(throws: WindowsProgram.ProgramError.self) {
            try WindowsProgram.run(readme, in: mine, wait: true, dryRun: true, log: { _ in })
        }
        #expect(throws: WindowsProgram.ProgramError.self) {
            try WindowsProgram.run(mine.url.appendingPathComponent("gone.exe"), in: mine,
                                   wait: true, dryRun: true, log: { _ in })
        }
    }

    /// What a bottle offers to start: what was installed into it, not the
    /// hundreds of binaries Wine keeps in its own Windows.
    @Test func listsProgramsWithoutWinesOwn() throws {
        let mine = try bottle()
        defer { try? fm.removeItem(at: mine.url.deletingLastPathComponent()) }
        let programs = WindowsProgram.installedPrograms(in: mine)
        #expect(programs.map(\.lastPathComponent) == ["thing.exe"])
        #expect(WindowsPath.windowsPath(for: programs[0], prefix: mine.url)
                == #"C:\Program Files\Thing\thing.exe"#)
    }
}
