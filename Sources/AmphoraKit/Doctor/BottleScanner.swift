import Foundation

public struct InstalledGame: Sendable {
    public enum Store: String, Sendable {
        case steam
        case epic
    }

    public let store: Store
    public let name: String
    public let steamAppID: Int?
    public let epicAppName: String?
    public let installURL: URL?
    /// The same directory as the engine sees it, e.g.
    /// `C:\Program Files\Epic Games\RedDeadRedemption2`. What `$GAME_DIR` means at launch.
    public let installWindowsPath: String?
    public let sizeBytes: Int64?
    public let launchExecutable: String?
    public let gameProcess: String?
    public let downloadIncomplete: Bool
}

public struct Bottle: Sendable {
    public enum Kind: String, Sendable {
        case crossover
        case amphora
    }

    public let name: String
    public let url: URL
    public let template: String?
    public let version: String?
    public let wineArch: String?
    /// The bottle's `[EnvironmentVariables]`, which CrossOver applies to every
    /// process in the bottle. Where MTL_HUD_ENABLED can be set permanently.
    public let environment: [String: String]
    public let games: [InstalledGame]
    public var kind: Kind = .crossover
    /// For Amphora bottles, the engine receipt id the bottle was created with.
    public var engineID: String? = nil
    /// For Amphora bottles, user folders still linked to the Mac's, e.g.
    /// `Desktop`; see ``HomeIsolation``.
    public var linkedHomeFolders: [String] = []

    /// The graphics backend this bottle forces, read the way CrossOver 26.3.0
    /// reads it: `CX_GRAPHICS_BACKEND` in `[EnvironmentVariables]` (values seen
    /// in CrossOver's own bottle UI: d3dmetal, dxmt, dxvk, wined3d), else the
    /// legacy `WINEDXVK=1` / `WINED3DMETAL=1` flags its bottle upgrade converts,
    /// DXVK first. nil means nothing is forced and CrossOver chooses at launch.
    public var graphicsBackend: String? {
        if let forced = environment["CX_GRAPHICS_BACKEND"], !forced.isEmpty { return forced }
        if environment["WINEDXVK"] == "1" { return "dxvk" }
        if environment["WINED3DMETAL"] == "1" { return "d3dmetal" }
        return nil
    }
}

/// Finds CrossOver bottles and the Steam and Epic games installed inside them.
public enum BottleScanner {
    public static let defaultRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/CrossOver/Bottles")

    /// Steamworks Common Redistributables: installed alongside games, not one.
    private static let nonGameSteamApps: Set<Int> = [228980]

    /// CrossOver bottles and Amphora's own, CrossOver first.
    public static func scanAll() -> [Bottle] {
        scan(root: defaultRoot) + scanAmphora()
    }

    /// Prefixes Amphora created, identified by their `amphora-bottle.json`.
    public static func scanAmphora(root: URL = AmphoraPaths.bottles) -> [Bottle] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            let url = root.appendingPathComponent(name)
            guard let config = AmphoraBottleConfig.load(from: url) else { return nil }
            return Bottle(name: config.name, url: url, template: nil, version: nil, wineArch: nil,
                          environment: [:], games: steamGames(prefix: url) + epicGames(prefix: url),
                          kind: .amphora, engineID: config.engineID,
                          linkedHomeFolders: HomeIsolation.links(prefix: url).map(\.name))
        }
    }

    public static func scan(root: URL = defaultRoot) -> [Bottle] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }

        return names.sorted().compactMap { name in
            let url = root.appendingPathComponent(name)
            let confURL = url.appendingPathComponent("cxbottle.conf")
            guard let text = try? String(contentsOf: confURL, encoding: .utf8) else { return nil }
            let conf = parseConf(text)
            return Bottle(
                name: name, url: url,
                template: conf["Bottle"]?["Template"],
                version: conf["Bottle"]?["Version"],
                wineArch: conf["Bottle"]?["WineArch"],
                environment: conf["EnvironmentVariables"] ?? [:],
                games: steamGames(prefix: url) + epicGames(prefix: url)
            )
        }
    }

    /// `cxbottle.conf`: `;;` comments, `[Section]` headers, `"Key" = "Value"`
    /// lines. Format verified on CrossOver 26.3.0 bottles.
    public static func parseConf(_ text: String) -> [String: [String: String]] {
        let entry = try! NSRegularExpression(pattern: #"^"([^"]*)"\s*=\s*"(.*)"\s*$"#)
        var sections: [String: [String: String]] = [:]
        var current = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                current = String(line.dropFirst().dropLast())
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if let m = entry.firstMatch(in: line, range: range),
               let k = Range(m.range(at: 1), in: line), let v = Range(m.range(at: 2), in: line) {
                sections[current, default: [:]][String(line[k])] = String(line[v])
            }
        }
        return sections
    }

    static func steamGames(prefix: URL) -> [InstalledGame] {
        let fm = FileManager.default
        let steamapps = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps")
        var libraries: [(host: URL, windows: String)] = [(steamapps, #"C:\Program Files (x86)\Steam"#)]
        if let vdf = try? String(contentsOf: steamapps.appendingPathComponent("libraryfolders.vdf"), encoding: .utf8),
           let folders = try? SteamLibraryFolders(parsing: vdf) {
            for lib in folders.libraries {
                if let host = WindowsPath.hostURL(for: lib.path, prefix: prefix)?.appendingPathComponent("steamapps"),
                   !libraries.contains(where: { $0.host.standardizedFileURL == host.standardizedFileURL }) {
                    libraries.append((host, lib.path))
                }
            }
        }

        var seen: Set<Int> = []
        var games: [InstalledGame] = []
        for (lib, windowsRoot) in libraries {
            let files = (try? fm.contentsOfDirectory(atPath: lib.path)) ?? []
            for file in files.sorted() where file.hasPrefix("appmanifest_") && file.hasSuffix(".acf") {
                guard let text = try? String(contentsOf: lib.appendingPathComponent(file), encoding: .utf8),
                      let app = try? SteamAppManifest(parsing: text),
                      !nonGameSteamApps.contains(app.appid), seen.insert(app.appid).inserted else { continue }
                let dir = lib.appendingPathComponent("common").appendingPathComponent(app.installdir)
                games.append(InstalledGame(
                    store: .steam, name: app.name, steamAppID: app.appid, epicAppName: nil,
                    installURL: dir,
                    installWindowsPath: windowsRoot + #"\steamapps\common\"# + app.installdir,
                    sizeBytes: app.sizeOnDisk.flatMap { $0 > 0 ? $0 : nil },
                    launchExecutable: nil, gameProcess: nil,
                    downloadIncomplete: app.downloadIncomplete
                ))
            }
        }
        return games
    }

    static func epicGames(prefix: URL) -> [InstalledGame] {
        let dir = prefix.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.sorted().filter { $0.hasSuffix(".item") }.compactMap { file in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)),
                  let m = try? EpicInstallManifest.parse(data) else { return nil }
            return InstalledGame(
                store: .epic, name: m.displayName, steamAppID: nil, epicAppName: m.appName,
                installURL: WindowsPath.hostURL(for: m.installLocation, prefix: prefix),
                installWindowsPath: m.installLocation,
                sizeBytes: m.installSize, launchExecutable: m.launchExecutable,
                gameProcess: m.gameProcess, downloadIncomplete: false
            )
        }
    }
}
