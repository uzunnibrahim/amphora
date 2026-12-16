import Foundation

/// The recipes this build can see, and how it finds them.
///
/// Three places, in order: `$AMPHORA_RECIPES`, a `recipes` folder inside the
/// running app bundle (build-app.sh copies the repo's recipes in), and the
/// `recipes` folder of the checkout the binary was built in, which is what a
/// development machine has. Distribution beyond that is Phase 4.
public enum RecipeLibrary {
    /// What a screen needs to show a recipe and match it to an installed game,
    /// without every caller parsing YAML again.
    public struct Entry: Sendable, Equatable {
        /// What the recipe hands Steam, when that is how it starts the game.
        public struct SteamLaunch: Sendable, Equatable {
            public let appID: Int
            public let arguments: [String]
        }

        public let id: String
        public let gameName: String
        public let url: URL
        public let steamAppIDs: Set<Int>
        public let epicAppNames: Set<String>
        public let backend: String?
        public let steamLaunch: SteamLaunch?
        public let unverifiedCount: Int

        public func matches(_ game: InstalledGame) -> Bool {
            (game.steamAppID.map(steamAppIDs.contains) ?? false)
                || (game.epicAppName.map(epicAppNames.contains) ?? false)
        }
    }

    public static func directory(bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        func folder(_ url: URL?) -> URL? {
            guard let url else { return nil }
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
        }
        if let env = ProcessInfo.processInfo.environment["AMPHORA_RECIPES"], !env.isEmpty {
            return folder(URL(fileURLWithPath: env))
        }
        if let bundled = folder(bundle.resourceURL?.appendingPathComponent("recipes")) {
            return bundled
        }
        let executable = bundle.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            // The schema beside them is what tells this repo's recipes from
            // any other folder that happens to be called "recipes".
            if let checkout = folder(directory.appendingPathComponent("recipes")),
               fm.fileExists(atPath: checkout.appendingPathComponent("schema/recipe.schema.json").path) {
                return checkout
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    /// Everything this machine can offer: the recipes the build ships with, plus
    /// the ones exported here, which win when both carry the same id -- a recipe
    /// written from this machine's own bottle describes this machine better.
    public static func all(builtIn: URL? = RecipeLibrary.directory(),
                           exported: URL = AmphoraPaths.recipes) -> [Entry] {
        var byID: [String: Entry] = [:]
        for entry in load(from: builtIn) { byID[entry.id] = entry }
        for entry in load(from: exported) { byID[entry.id] = entry }
        return byID.values.sorted { $0.id < $1.id }
    }

    /// Every recipe in `directory` that parses, id order. A file that does not
    /// parse is left out rather than reported here: `amphora verify` is where
    /// broken recipes are meant to show up.
    public static func load(from directory: URL? = RecipeLibrary.directory()) -> [Entry] {
        guard let directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { $0.hasSuffix(".yaml") }.sorted().compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let doc = try? YAMLLoader.load(contentsOf: url), let id = doc["id"]?.string else { return nil }
            let stores = doc["game"]?["stores"]?.array ?? []
            let target = doc["launch"]?["target"]
            var steamLaunch: Entry.SteamLaunch?
            if target?["kind"]?.string == "steam_app", let appID = target?["steam_appid"]?.intValue {
                steamLaunch = Entry.SteamLaunch(appID: appID,
                                                arguments: target?["args"]?.array?.compactMap(\.string) ?? [])
            }
            return Entry(
                id: id,
                gameName: doc["game"]?["name"]?.string ?? id,
                url: url,
                steamAppIDs: Set(stores.compactMap { $0["steam_appid"]?.intValue }),
                epicAppNames: Set(stores.compactMap { $0["epic_app_name"]?.string }),
                backend: doc["requires"]?["engine"]?["backend"]?.string,
                steamLaunch: steamLaunch,
                unverifiedCount: doc["unverified"]?.array?.count ?? 0)
        }
    }

    /// Recipe ids already applied to a bottle, from the record apply leaves.
    public static func applied(in bottle: Bottle) -> Set<String> {
        let file = bottle.url.appendingPathComponent("amphora-applied.json")
        guard let data = try? Data(contentsOf: file),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        // One that stopped half-way left a record for undo, not a set-up game.
        return Set(entries.filter { ($0.value as? [String: Any])?["partial"] as? Bool != true }.keys)
    }
}
