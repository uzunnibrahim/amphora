import Foundation
import Testing
@testable import AmphoraKit

@Suite("Store manifests")
struct StoreManifestTests {
    private func text(_ path: String) throws -> String {
        try String(contentsOf: TestPaths.fixture(path), encoding: .utf8)
    }

    @Test func steamAppManifestFromRealHalfDownload() throws {
        let app = try SteamAppManifest(parsing: text("steam/appmanifest_292030.acf"))
        #expect(app.appid == 292030)
        #expect(app.name == "The Witcher 3: Wild Hunt - Complete Edition")
        #expect(app.installdir == "The Witcher 3")
        #expect(app.bytesToDownload == 55_386_885_168)
        #expect(app.downloadIncomplete)
    }

    @Test func libraryFoldersUnescapesWindowsPaths() throws {
        let folders = try SteamLibraryFolders(parsing: text("steam/libraryfolders.vdf"))
        #expect(folders.libraries == [
            .init(path: #"C:\Program Files (x86)\Steam"#, appids: [228980, 292030, 325610]),
        ])
    }

    @Test func epicManifestSeparatesLauncherFromGameProcess() throws {
        let rdr2 = try EpicInstallManifest.parse(Data(contentsOf: TestPaths.fixture("epic/944DFE1E140E1BEC5C9BC98C4A430773.item")))
        #expect(rdr2.appName == "Heather")
        #expect(rdr2.launchExecutable == "PlayRDR2.exe")
        #expect(rdr2.gameProcess == "RDR2.exe")
        #expect(rdr2.installSize == 128_388_029_664)

        let tombRaider = try EpicInstallManifest.parse(Data(contentsOf: TestPaths.fixture("epic/627DCD876040B867E817C4C18CA3C5C.item")))
        #expect(tombRaider.gameProcess == nil)
    }

    @Test func keyValuesHandlesCommentsEscapesAndNesting() throws {
        let kv = try KeyValues.parse("""
        // comment
        "root" { "a" "say \\"hi\\"" "nested" { "x" "1" } }
        """)
        #expect(kv["root"]?["a"]?.string == #"say "hi""#)
        #expect(kv["ROOT"]?["nested"]?["x"]?.string == "1")
    }

    @Test(arguments: [#""a" {"#, #""a""#, "}"])
    func keyValuesRejectsMalformed(_ input: String) {
        #expect(throws: KeyValues.ParseError.self) { try KeyValues.parse(input) }
    }

    @Test func windowsPathFollowsDosdevicesLinks() throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("amphora-prefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: prefix) }
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("drive_c/Program Files"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("dosdevices"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: prefix.appendingPathComponent("dosdevices/c:").path, withDestinationPath: "../drive_c")

        let url = WindowsPath.hostURL(for: #"C:\Program Files\Epic Games"#, prefix: prefix)
        #expect(url?.standardizedFileURL.path == prefix.appendingPathComponent("drive_c/Program Files/Epic Games").standardizedFileURL.path)
        #expect(WindowsPath.hostURL(for: #"D:\Games"#, prefix: prefix) == nil)
    }
}

@Suite("Store art")
struct GameArtTests {
    private let fm = FileManager.default

    /// Steam's own layout, as it is in the bottle on this machine: the art sits
    /// in a folder named by a content hash, so only the file name is stable.
    @Test func findsTheHeaderSteamCachedInTheBottle() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("amphora-art-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let cache = root.appendingPathComponent(
            "drive_c/Program Files (x86)/Steam/appcache/librarycache/292030")
        let hashed = cache.appendingPathComponent("5a7a2399a11c45fc20e8210fac80e90172f3fcd6")
        let other = cache.appendingPathComponent("47b9d2d162fffa30c2123b5d995cd73f83643673")
        try fm.createDirectory(at: hashed, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        fm.createFile(atPath: hashed.appendingPathComponent("library_header.jpg").path, contents: Data())
        fm.createFile(atPath: other.appendingPathComponent("library_capsule.jpg").path, contents: Data())

        let bottle = Bottle(name: "Steam", url: root, template: nil, version: nil, wineArch: nil,
                            environment: [:], games: [], kind: .amphora, engineID: "whiskywine-3.1.1")
        let found = GameArt.steamArtInBottles(appID: 292030, bottles: [bottle])
        #expect(found?.lastPathComponent == "library_header.jpg", "the header is the shape a row wants")
        #expect(GameArt.steamArtInBottles(appID: 480, bottles: [bottle]) == nil)
        #expect(GameArt.steamHeaderURL(appID: 292030).absoluteString.hasSuffix("/292030/header.jpg"))
    }
}
