import Foundation
import Testing
@testable import AmphoraKit

@Suite("Wine Mono and Epic Online Services")
struct DotNetSupportTests {
    private let fm = FileManager.default

    private func tempDir(_ label: String) throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("amphora-\(label)-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data())
    }

    /// mscoree.dll names its runtime folder in UTF-16, and only that folder
    /// counts: Wine 11.0 wants wine-mono-10.4.1, Wine 11.17 wine-mono-11.3.0.
    @Test func bundledRuntimeMustBeTheOneMscoreeExpects() throws {
        let root = try tempDir("mono")
        defer { try? fm.removeItem(at: root) }
        let wineRoot = root.appendingPathComponent("Libraries/Wine")
        let wine = wineRoot.appendingPathComponent("bin/wine")
        try touch(wine)
        var dll = Data([0x4d, 0x5a, 0x90, 0x00])
        dll.append(Data(#"\wine-mono-10.4.1"#.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }))
        dll.append(Data([0, 0, 0x41, 0]))
        let mscoree = wineRoot.appendingPathComponent("lib/wine/x86_64-windows/mscoree.dll")
        try touch(mscoree)
        try dll.write(to: mscoree)

        #expect(WineMono.expectedRuntimeName(mscoree: mscoree) == "wine-mono-10.4.1")
        #expect(WineMono.bundledRuntime(wineBinary: wine) == nil, "the engine ships no runtime yet")
        let mono = wineRoot.appendingPathComponent("share/wine/mono")
        try touch(mono.appendingPathComponent("wine-mono-11.3.0/support/winemono-support.msi"))
        #expect(WineMono.bundledRuntime(wineBinary: wine) == nil, "a runtime of another version makes Wine open its download dialog")
        try touch(mono.appendingPathComponent("wine-mono-10.4.1/support/winemono-support.msi"))
        #expect(WineMono.bundledRuntime(wineBinary: wine)?.lastPathComponent == "wine-mono-10.4.1")
    }

    /// The key an installed support package left in system.reg on 2026-09-15.
    @Test func readsTheSupportPackageFromSystemReg() throws {
        let prefix = try tempDir("mono-reg")
        defer { try? fm.removeItem(at: prefix) }
        #expect(!WineMono.isInstalled(prefix: prefix))
        let reg = prefix.appendingPathComponent("system.reg")
        try Data(#"[Software\\Wine\\Mono] 1789455895"#.utf8).write(to: reg)
        #expect(!WineMono.isInstalled(prefix: prefix))
        try Data(#"[Software\\Microsoft\\Windows\\CurrentVersion\\Installer\\UpgradeCodes\\906426ED5B6CA6842947FEB058F4B65C] 1789455895"#.utf8).write(to: reg)
        #expect(WineMono.isInstalled(prefix: prefix))
    }

    @Test func nothingRunsWithoutARuntimeOrAnInstaller() throws {
        let prefix = try tempDir("dotnet-none")
        defer { try? fm.removeItem(at: prefix) }
        let noWine = prefix.appendingPathComponent("missing/bin/wine")
        #expect(try WineMono.ensureInstalled(prefix: prefix, wine: noWine, log: { _ in }) == false)
        #expect(try EpicOnlineServices.ensureInstalled(prefix: prefix, wine: noWine, log: { _ in }) == false)
    }

    @Test func epicOnlineServicesCountsAsInstalledByItsHost() throws {
        let prefix = try tempDir("eos")
        defer { try? fm.removeItem(at: prefix) }
        try fm.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")
        #expect(!EpicOnlineServices.isInstalled(prefix: prefix))
        try touch(prefix.appendingPathComponent("drive_c/Program Files (x86)/Epic Games/Epic Online Services/service/EpicOnlineServicesHost.exe"))
        #expect(EpicOnlineServices.isInstalled(prefix: prefix))
    }
}
