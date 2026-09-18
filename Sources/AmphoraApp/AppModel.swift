import AmphoraKit
import Foundation
import Observation

struct ActivityEntry: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let text: String
}

/// A failure the dashboard itself found, before AmphoraKit was asked to do anything.
struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Everything the dashboard shows and does, through the same AmphoraKit calls
/// the CLI uses. Probes and actions run off the main thread; results land on it.
@MainActor
@Observable
final class AppModel {
    private(set) var system: SystemInfo?
    private(set) var engines: [EngineInstall] = []
    private(set) var bottles: [Bottle] = []
    private(set) var accounts: [StoreAccountStatus] = []
    private(set) var runningExecutables: Set<String> = []
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?

    private(set) var activity: [ActivityEntry] = []
    /// Title of the action in progress; one at a time.
    private(set) var busyTask: String?
    private(set) var gameSettings: [String: GameSettings] = GameSettingsStore.load()
    private(set) var recipes: [RecipeLibrary.Entry] = []
    /// The same report `amphora doctor` prints, for the Overview screen.
    private(set) var doctor: DoctorReport?
    /// Recipe ids already applied, by bottle path.
    private(set) var appliedRecipes: [String: Set<String>] = [:]
    /// Bottles whose Epic launcher is already being watched, so opening it
    /// twice does not start two watchers.
    private var installWatchers: Set<String> = []

    /// Betas, engines carrying an experimental layer and Wine's own branches are
    /// reached for on purpose, so they stay out of every list until this is
    /// turned on. The choice outlives the window.
    var showBetaEngines: Bool = UserDefaults.standard.bool(forKey: "showBetaEngines") {
        didSet {
            UserDefaults.standard.set(showBetaEngines, forKey: "showBetaEngines")
            Task { await refresh() }
        }
    }

    /// Engines, bottles, live readings and store accounts are what someone
    /// building a recipe needs and what someone who just wants to play never
    /// opens, so those screens are off until asked for.
    var showAdvancedScreens: Bool = UserDefaults.standard.bool(forKey: "showAdvancedScreens") {
        didSet { UserDefaults.standard.set(showAdvancedScreens, forKey: "showAdvancedScreens") }
    }

    /// Checks that block something, worst first. The banner shows the first.
    var problems: [DoctorReport.Check] {
        (doctor?.checks ?? []).filter { $0.status == .missing }
    }

    var amphoraBottles: [Bottle] { bottles.filter { $0.kind == .amphora } }
    var installedEngineReceipts: [EngineReceipt] { EngineReceipt.installed().map(\.receipt) }

    /// The engines to show. Everything that acts on an engine still uses the
    /// full list, so a bottle made with a beta keeps working while it is hidden.
    var listedEngines: [EngineInstall] { showBetaEngines ? engines : engines.filter { !$0.isPreview } }
    var listedEngineReceipts: [EngineReceipt] {
        showBetaEngines ? installedEngineReceipts : installedEngineReceipts.filter { !$0.isPreview }
    }
    var listedCatalog: [EngineRelease] {
        showBetaEngines ? EngineCatalog.pinned : EngineCatalog.pinned.filter { !$0.isPreview }
    }

    private struct Snapshot: Sendable {
        let system: SystemInfo
        let engines: [EngineInstall]
        let bottles: [Bottle]
        let accounts: [StoreAccountStatus]
        let running: Set<String>
        let recipes: [RecipeLibrary.Entry]
        let applied: [String: Set<String>]
        let doctor: DoctorReport
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let showBetas = showBetaEngines
        let snapshot = await Task.detached(priority: .userInitiated) {
            let bottles = BottleScanner.scanAll()
            var applied: [String: Set<String>] = [:]
            for bottle in bottles where bottle.kind == .amphora {
                applied[bottle.url.path] = RecipeLibrary.applied(in: bottle)
            }
            let system = SystemInfo.probe()
            let engines = EngineProbe.probe()
            let recipes = RecipeLibrary.all()
            return Snapshot(system: system, engines: engines, bottles: bottles,
                            accounts: AccountScanner.scan(bottles: bottles),
                            running: Set(WineProcesses.list().map { $0.exeName.lowercased() }),
                            recipes: recipes, applied: applied,
                            doctor: DoctorReport.build(system: system, engines: engines, bottles: bottles,
                                                       recipeFiles: recipes.map(\.url), showBetas: showBetas))
        }.value
        system = snapshot.system
        engines = snapshot.engines
        bottles = snapshot.bottles
        accounts = snapshot.accounts
        runningExecutables = snapshot.running
        recipes = snapshot.recipes
        appliedRecipes = snapshot.applied
        doctor = snapshot.doctor
        lastRefresh = Date()
        isRefreshing = false
        // However the launcher was started -- from here, from the terminal, or
        // by its own shortcut -- the folders it will be asked to install into
        // have to be ready before anyone presses Install.
        if snapshot.running.contains("epicgameslauncher.exe") {
            for bottle in snapshot.bottles where bottle.kind == .amphora {
                if StoreInstaller.installedClient(.epic, in: bottle) != nil {
                    watchForInstallFolders(in: bottle)
                }
            }
        }
    }

    // MARK: - Activity

    func log(_ text: String) {
        activity.append(ActivityEntry(date: Date(), text: text))
        if activity.count > 800 { activity.removeFirst(activity.count - 800) }
    }

    /// Runs a blocking AmphoraKit call in the background, streaming its log lines
    /// into the activity list, then refreshes. Only the work leaves the main
    /// actor; the model is touched from it alone, so nothing races.
    private func perform(_ title: String, _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> Void) {
        guard busyTask == nil else { return }
        busyTask = title
        log("▶ \(title)")
        let model = self
        Task { @MainActor in
            let sink: @Sendable (String) -> Void = { line in
                Task { @MainActor in model.log(line) }
            }
            let failure: String? = await Task.detached(priority: .userInitiated) {
                do {
                    try work(sink)
                    return nil
                } catch {
                    return "\(error)"
                }
            }.value
            if let failure {
                model.log("✗ \(title): \(failure)")
            } else {
                model.log("✓ \(title)")
            }
            model.busyTask = nil
            await model.refresh()
        }
    }

    // MARK: - Actions

    func installEngine(_ release: EngineRelease) {
        perform("Install \(release.backend) \(release.version)") { log in
            try EngineInstaller(release: release).install(log: log)
        }
    }

    func createBottle(name: String, engineID: String) {
        perform("Create bottle \(name)") { log in
            guard let engine = EngineReceipt.installed().first(where: { $0.receipt.id == engineID }) else {
                throw BottleManager.BottleError("engine \(engineID) is not installed")
            }
            try BottleManager.create(name: name, engine: engine, log: log)
        }
    }

    func installStore(_ store: StoreClient, into bottle: Bottle) {
        perform("Install \(store.displayName) in \(bottle.name)") { log in
            try StoreInstaller.install(store, into: bottle, log: log)
        }
    }

    func openStore(_ store: StoreClient, in bottle: Bottle, environment: [String: String] = [:]) {
        perform("Open \(store.displayName)") { log in
            try StoreInstaller.open(store, in: bottle, environment: environment, log: log)
        }
        if store.id == StoreClient.epic.id { watchForInstallFolders(in: bottle) }
    }

    /// While the Epic launcher is up, makes each folder its install dialog
    /// points at before the user presses Install. See
    /// `StoreInstaller.allowPendingInstall` for why that is the moment.
    func watchForInstallFolders(in bottle: Bottle) {
        guard installWatchers.insert(bottle.url.path).inserted else { return }
        Task { [weak self] in
            defer { self?.installWatchers.remove(bottle.url.path) }
            var idle = 0
            while idle < 40 {
                try? await Task.sleep(for: .seconds(3))
                let running = await Task.detached(priority: .utility) {
                    WineProcesses.list().contains { $0.exeName.lowercased() == "epicgameslauncher.exe" }
                }.value
                guard running else {
                    idle += 1
                    continue
                }
                idle = 0
                let made = await Task.detached(priority: .utility) {
                    StoreInstaller.allowPendingInstalls(in: bottle)
                }.value
                for folder in made {
                    self?.log("prepared \(folder.lastPathComponent) so the launcher's install check accepts it")
                }
            }
        }
    }

    /// Starts a game the way its recipe says, and falls back to handing Steam
    /// `-applaunch <appid>` when it has no recipe yet. Launch writes nothing to
    /// the bottle, so a recipe that needs its overrides wants Apply first.
    func play(_ game: InstalledGame, in bottle: Bottle) {
        let arguments = settings(for: game).launchArguments
        let recipe = self.recipe(for: game)
        let engines = self.engines
        let bottles = self.bottles
        perform("Play \(game.name)") { log in
            if let recipe {
                let document = try YAMLLoader.load(contentsOf: recipe.url)
                let plan = try LaunchPlan.make(recipe: document, engines: engines, bottles: bottles,
                                               system: .probe(), bottleName: bottle.name)
                var options = Launcher.Options()
                // The dashboard should not sit on one task for five minutes.
                options.watchSeconds = 90
                _ = try Launcher(plan: plan, options: options, log: log).run()
                return
            }
            guard let appID = game.steamAppID else {
                throw AppError("\(game.name) has no recipe yet, and only Steam games can be started without one. Write a recipe for it first.")
            }
            try StoreInstaller.open(.steam, in: bottle, arguments: ["-applaunch", String(appID)] + arguments, log: log)
        }
    }

    /// Reads what the client left behind and says where it stopped. Changes
    /// nothing, so it is safe to press at any time.
    func diagnose(_ store: StoreClient, in bottle: Bottle) {
        perform("Check \(store.displayName) in \(bottle.name)") { log in
            for check in LauncherDiagnosis.checks(for: store, in: bottle) {
                let mark: String
                switch check.status {
                case .ok: mark = "✓"
                case .warning: mark = "!"
                case .missing: mark = "✗"
                case .unknown: mark = "?"
                }
                log("\(mark) \(check.title): \(check.detail)")
                if let fix = check.fix { log("  → \(fix)") }
            }
        }
    }

    func enableDXVK(executable: String, in bottle: Bottle) {
        perform("DXVK for \(executable)") { log in
            try StoreInstaller.applyDXVK(executables: [executable], in: bottle, log: log)
        }
    }

    func installRosetta() {
        perform("Install Rosetta 2") { log in
            try Rosetta.install(log: log)
        }
    }

    func isolateHome(_ bottle: Bottle) {
        perform("Keep \(bottle.name)'s folders inside the bottle") { log in
            try HomeIsolation.isolate(prefix: bottle.url, log: log)
        }
    }

    /// Runs a setup file the user downloaded, in a bottle. It is waited on,
    /// because the answer to "did it install" is its exit status.
    func installProgram(_ file: URL, into bottle: Bottle) {
        perform("Install \(file.lastPathComponent) into \(bottle.name)") { log in
            try WindowsProgram.run(file, in: bottle, wait: true, log: log)
        }
    }

    /// Starts a program already inside a bottle and returns; its output goes to
    /// a log file there. For anything installed outside a store, which is why no
    /// recipe names it.
    func startProgram(_ file: URL, in bottle: Bottle) {
        perform("Start \(file.lastPathComponent)") { log in
            try WindowsProgram.run(file, in: bottle, wait: false, log: log)
        }
    }

    /// Deletes a bottle and everything in it. The confirmation happens in the
    /// view, which shows what `BottleManager.contents` found first.
    func removeBottle(_ bottle: Bottle) {
        perform("Delete \(bottle.name)") { log in
            try BottleManager.remove(bottle, confirmed: true, log: log)
        }
    }

    // MARK: - Recipes

    func recipe(for game: InstalledGame) -> RecipeLibrary.Entry? {
        recipes.first { $0.matches(game) }
    }

    func isApplied(_ recipe: RecipeLibrary.Entry, in bottle: Bottle) -> Bool {
        appliedRecipes[bottle.url.path]?.contains(recipe.id) ?? false
    }

    /// Writes a recipe from what this bottle holds, into Amphora's own recipes
    /// folder, where the next refresh picks it up.
    func exportRecipe(for game: InstalledGame, in bottle: Bottle) {
        let arguments = settings(for: game).launchArguments
        perform("Write a recipe for \(game.name)") { log in
            let engine = try StoreInstaller.engine(for: bottle)
            let export = try RecipeExporter.export(bottle: bottle, engine: engine.receipt,
                                                   engineDirectory: engine.directory, game: game,
                                                   launchArguments: arguments)
            for finding in export.findings { log("read     \(finding)") }
            let file = AmphoraPaths.recipes.appendingPathComponent("\(export.id).yaml")
            try FileManager.default.createDirectory(at: AmphoraPaths.recipes, withIntermediateDirectories: true)
            try export.yaml.write(to: file, atomically: true, encoding: .utf8)
            log("wrote    \(ReportRenderer.tilde(file.path))")
        }
    }

    /// Puts back what the recipe replaced, from what apply wrote down.
    func undoRecipe(_ recipe: RecipeLibrary.Entry, in bottle: Bottle) {
        perform("Undo \(recipe.id) in \(bottle.name)") { log in
            let engine = try StoreInstaller.engine(for: bottle)
            let undone = try RecipeApplier.undo(recipeID: recipe.id, bottle: bottle, engine: engine, log: log)
            log("undone   \(undone) change(s)")
        }
    }

    /// Verifies the recipe first, for the same reason the CLI does: checking a
    /// machine against a malformed recipe produces confident nonsense.
    func applyRecipe(_ recipe: RecipeLibrary.Entry, to bottle: Bottle, game: InstalledGame) {
        perform("Apply \(recipe.id)") { log in
            let report = RecipeVerifier().verify(fileAt: recipe.url)
            guard report.errors.isEmpty else {
                throw AppError("\(recipe.url.lastPathComponent) does not verify: "
                               + report.errors.map { "\($0.location): \($0.message)" }.joined(separator: "; "))
            }
            let document = try YAMLLoader.load(contentsOf: recipe.url)
            let engine = try StoreInstaller.engine(for: bottle)
            let plan = try RecipeApplier.plan(recipe: document, bottle: bottle, engine: engine,
                                              game: game, system: .probe())
            for note in plan.notes { log("note     \(note)") }
            let applied = try RecipeApplier.apply(plan, bottle: bottle, engine: engine, log: log)
            log("applied  \(applied) change(s)")
        }
    }

    // MARK: - Game settings

    func settings(for game: InstalledGame) -> GameSettings {
        GameSettingsStore.settings(for: game, in: gameSettings,
                                   recipeDefault: recipe(for: game)?.steamLaunch?.arguments)
    }

    func setLaunchArguments(_ text: String, for game: InstalledGame) {
        var entry = gameSettings[GameSettingsStore.key(for: game)] ?? GameSettings()
        entry.launchArguments = text.split(separator: " ").map(String.init)
        write(entry, for: game, what: "launch arguments")
    }

    func setPreferredBottle(_ name: String?, for game: InstalledGame) {
        var entry = gameSettings[GameSettingsStore.key(for: game)] ?? settings(for: game)
        entry.preferredBottle = name
        write(entry, for: game, what: "which copy to use")
    }

    private func write(_ entry: GameSettings, for game: InstalledGame, what: String) {
        gameSettings[GameSettingsStore.key(for: game)] = entry
        do {
            try GameSettingsStore.save(gameSettings)
        } catch {
            log("✗ could not save \(what): \(error)")
        }
    }

    /// Puts a game on the Desktop as a small application with its own artwork,
    /// which runs the same command Play does.
    func addToDesktop(_ game: InstalledGame, in bottle: Bottle) {
        let arguments: [String]
        if let recipe = recipe(for: game) {
            arguments = ["launch", recipe.id, "--bottle", bottle.name]
        } else if let appID = game.steamAppID {
            arguments = ["stores", "open", "steam", "--bottle", bottle.name, "--",
                         "-applaunch", String(appID)] + settings(for: game).launchArguments
        } else {
            log("✗ \(game.name) has no recipe yet, and only a Steam game can be started without one")
            return
        }
        let art = GameArt.artOnDisk(for: game, bottles: amphoraBottles)
        let name = game.name
        let bundle = Bundle.main.bundleURL
        perform("Put \(game.name) on the Desktop") { log in
            let icon = try? GameIcon.makeICNS(from: art, name: name, into: AmphoraPaths.artwork)
            try DesktopShortcut.make(name: name, arguments: arguments, amphoraApp: bundle,
                                     icon: icon, log: log)
        }
    }

    // MARK: - The games, as one entry each

    /// A game and every bottle it is installed in. The same game in two bottles
    /// is one game with two copies, not two games: the list is for picking what
    /// to play, and which copy it runs from belongs in its details.
    struct GameEntry: Identifiable {
        let key: String
        let copies: [(bottle: Bottle, game: InstalledGame)]
        /// The copy to act on: the one that was chosen, else one with the
        /// recipe already applied, else the first.
        let current: (bottle: Bottle, game: InstalledGame)
        var id: String { key }
        var game: InstalledGame { current.game }
        var bottle: Bottle { current.bottle }
    }

    var gameEntries: [GameEntry] {
        var order: [String] = []
        var grouped: [String: [(bottle: Bottle, game: InstalledGame)]] = [:]
        for bottle in amphoraBottles {
            for game in bottle.games {
                let key = GameSettingsStore.key(for: game)
                if grouped[key] == nil { order.append(key) }
                grouped[key, default: []].append((bottle, game))
            }
        }
        return order.compactMap { key in
            guard let copies = grouped[key], let first = copies.first else { return nil }
            let chosen = copies.first { $0.bottle.name == gameSettings[key]?.preferredBottle }
                ?? copies.first { copy in
                    guard let entry = recipe(for: copy.game) else { return false }
                    return isApplied(entry, in: copy.bottle)
                }
                ?? first
            return GameEntry(key: key, copies: copies, current: chosen)
        }
    }
}

