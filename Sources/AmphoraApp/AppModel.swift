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
    /// The last thing that went wrong, until it is dismissed.
    var lastFailure: Failure?
    private(set) var gameSettings: [String: GameSettings] = GameSettingsStore.load()
    private(set) var recipes: [RecipeLibrary.Entry] = []
    /// The same report `amphora doctor` prints, for the Overview screen.
    private(set) var doctor: DoctorReport?
    /// Recipe ids already applied, by bottle path.
    private(set) var appliedRecipes: [String: Set<String>] = [:]

    /// Set when installing Rosetta 2 on its own did not work, so the banner
    /// offers the button instead of trying again behind someone's back.
    private(set) var rosettaNeedsHelp = false
    private var triedRosetta = false

    /// Checks that block something and that Amphora cannot fix by itself,
    /// worst first. The banner shows the first. A missing engine is never one:
    /// the first store or game that needs it downloads it. Nor is Rosetta 2,
    /// until installing it automatically has failed.
    var problems: [DoctorReport.Check] {
        (doctor?.checks ?? []).filter { check in
            guard check.status == .missing, check.title != "Wine engine" else { return false }
            return check.title != "Rosetta 2" || rosettaNeedsHelp
        }
    }

    var amphoraBottles: [Bottle] { bottles.filter { $0.kind == .amphora } }
    var installedEngineReceipts: [EngineReceipt] { EngineReceipt.installed().map(\.receipt) }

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

    /// Asked for while one was already reading the disk: what that one saw may
    /// be older than what the asker just changed, so it reads once more.
    private var refreshAgain = false

    func refresh() async {
        guard !isRefreshing else {
            refreshAgain = true
            return
        }
        isRefreshing = true
        var snapshot = await Self.snapshot()
        while refreshAgain {
            refreshAgain = false
            snapshot = await Self.snapshot()
        }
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
        // Every Windows game needs Rosetta 2, and installing it asks nothing of
        // anyone, so it is put in place as soon as Amphora sees it is missing.
        if !snapshot.system.rosettaInstalled, !triedRosetta, busyTask == nil {
            triedRosetta = true
            installRosetta()
        }
    }

    /// Everything the screens show, read off the main thread.
    nonisolated private static func snapshot() async -> Snapshot {
        await Task.detached(priority: .userInitiated) {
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
                                                       recipeFiles: recipes.map(\.url)))
        }.value
    }

    // MARK: - Activity

    func log(_ text: String) {
        activity.append(ActivityEntry(date: Date(), text: text))
        if activity.count > 800 { activity.removeFirst(activity.count - 800) }
    }

    /// Runs a blocking AmphoraKit call in the background, streaming its log lines
    /// into the activity list, then refreshes. Only the work leaves the main
    /// actor; the model is touched from it alone, so nothing races. Work that
    /// runs Windows code (`windows`) gets Rosetta 2 first if macOS has lost it,
    /// which an update can do.
    private func perform(_ title: String, windows: Bool = false,
                         _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> Void) {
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
                    if windows, !Rosetta.canRunIntelCode() { try Rosetta.install(log: sink) }
                    try work(sink)
                    return nil
                } catch let error as Rosetta.InstallError {
                    return "rosetta: \(error)"
                } catch {
                    return "\(error)"
                }
            }.value
            if failure?.hasPrefix("rosetta: ") == true { model.rosettaNeedsHelp = true }
            if let failure {
                model.log("✗ \(title): \(failure)")
                model.lastFailure = Failure(title: title, detail: failure)
            } else {
                model.log("✓ \(title)")
            }
            model.busyTask = nil
            await model.refresh()
        }
    }

    /// What to put in front of someone when something did not work. The detail
    /// is the machinery's own words, which belong behind one line rather than
    /// in the sentence.
    struct Failure: Identifiable {
        let title: String
        let detail: String
        var id: String { title + detail }
    }

    // MARK: - Actions

    /// Adds a store: everything it needs, in one step.
    ///
    /// A game needs a Windows layer, a place to keep it and the store's own
    /// client. None of that is a choice anyone opens this app to make, so
    /// Amphora installs whatever is missing, names the place after the store,
    /// and reports the lot as one piece of work.
    func addStore(_ store: StoreClient) {
        if let existing = bottle(for: store) {
            openStore(store, in: existing)
            return
        }
        let name = store.id == StoreClient.epic.id ? "Epic Games" : store.displayName
        perform(String(localized: "Setting up \(store.displayName)"), windows: true) { log in
            let engine = try Self.engineToUse(log: log)
            if !BottleScanner.scanAmphora().contains(where: { $0.name == name }) {
                _ = try BottleManager.create(name: name, engine: engine, log: log)
            }
            guard let place = BottleScanner.scanAmphora().first(where: { $0.name == name }) else {
                throw AppError("Amphora could not make a place for \(store.displayName).")
            }
            try StoreInstaller.install(store, into: place, log: log)
            try StoreInstaller.open(store, in: place, environment: Self.playEnvironment(for: store), log: log)
        }
    }

    /// What a store is started with because of a choice in Settings. Games
    /// inherit it from the store that starts them, which is why the frame-rate
    /// counter takes effect the next time the store is opened. It is DXVK's own
    /// counter, and Steam is the store whose games Amphora runs on DXVK.
    nonisolated static func playEnvironment(for store: StoreClient) -> [String: String] {
        store.id == StoreClient.steam.id && UserDefaults.standard.bool(forKey: "steamFPSCounter")
            ? ["DXVK_HUD": "fps"] : [:]
    }

    /// Puts a store's client back when its files have gone missing from the
    /// place its games are in, rather than telling anyone to.
    nonisolated private static func ensureClient(_ store: StoreClient, in bottle: Bottle,
                                                 log: @escaping @Sendable (String) -> Void) throws {
        if StoreInstaller.installedClient(store, in: bottle) == nil {
            try StoreInstaller.install(store, into: bottle, log: log)
        }
    }

    /// Where a store's client lives, if it is anywhere.
    func bottle(for store: StoreClient) -> Bottle? {
        amphoraBottles.first { StoreInstaller.installedClient(store, in: $0) != nil }
    }

    /// The folder name of the place for programs from outside a store. It is a
    /// name on disk, so it is the same in every language: a translated one
    /// carries letters a bottle's name may not ("Diğer Oyunlar"), and would
    /// stop matching the day the Mac's language changed.
    nonisolated static let downloadsBottleName = "Other Games"

    /// Runs a setup file somebody downloaded. Where it lands is Amphora's
    /// problem: it keeps one place for everything that did not come from a
    /// store, and makes it the first time one is needed.
    func installDownloaded(_ file: URL) {
        let name = Self.downloadsBottleName
        perform(String(localized: "Installing \(file.lastPathComponent)"), windows: true) { log in
            try WindowsProgram.run(file, in: Self.place(named: name, log: log), wait: true, log: log)
        }
    }

    /// Starts something installed from a downloaded file.
    func startDownloaded(_ file: URL, in bottle: Bottle) {
        perform(String(localized: "Starting \(file.lastPathComponent)"), windows: true) { log in
            try WindowsProgram.run(file, in: bottle, wait: false, log: log)
        }
    }

    /// The place programs from outside a store live, once there is one.
    var placeForDownloads: Bottle? {
        amphoraBottles.first { $0.name == Self.downloadsBottleName }
    }

    /// The Windows layer to build on: the finished one already installed, else
    /// the one Amphora ships a pin for, downloaded now.
    nonisolated private static func engineToUse(
        log: @escaping @Sendable (String) -> Void
    ) throws -> (receipt: EngineReceipt, directory: URL) {
        let installed = EngineReceipt.installed().filter { !$0.receipt.isPreview }
        if let ready = installed.first(where: { $0.receipt.backend == "whiskywine" }) ?? installed.first {
            return ready
        }
        guard let release = EngineCatalog.release(for: "whiskywine") else {
            throw AppError("Amphora has no Windows layer to install.")
        }
        try EngineInstaller(release: release).install(log: log)
        guard let made = EngineReceipt.installed().first(where: { $0.receipt.id == release.id }) else {
            throw AppError("The Windows layer did not install.")
        }
        return made
    }

    nonisolated private static func place(named name: String,
                                          log: @escaping @Sendable (String) -> Void) throws -> Bottle {
        if let existing = BottleScanner.scanAmphora().first(where: { $0.name == name }) { return existing }
        _ = try BottleManager.create(name: name, engine: try engineToUse(log: log), log: log)
        guard let made = BottleScanner.scanAmphora().first(where: { $0.name == name }) else {
            throw AppError("Amphora could not make a place to install into.")
        }
        return made
    }

    func openStore(_ store: StoreClient, in bottle: Bottle, environment: [String: String] = [:]) {
        perform(String(localized: "Opening \(store.displayName)"), windows: true) { log in
            try Self.ensureClient(store, in: bottle, log: log)
            try StoreInstaller.open(store, in: bottle,
                                    environment: Self.playEnvironment(for: store).merging(environment) { $1 },
                                    log: log)
        }
    }

    /// Starts a game the way its recipe says, and falls back to handing Steam
    /// `-applaunch <appid>` when it has no recipe yet. Launch itself writes
    /// nothing to the bottle, so a recipe that has not been set up there yet is
    /// set up first: Play is the one button, and a game started without its
    /// overrides and graphics stack only fails further in.
    func play(_ game: InstalledGame, in bottle: Bottle) {
        let arguments = settings(for: game).launchArguments
        let recipe = self.recipe(for: game)
        let engines = self.engines
        let bottles = self.bottles
        perform(String(localized: "Starting \(game.name)"), windows: true) { log in
            if game.store == .steam { try Self.ensureClient(.steam, in: bottle, log: log) }
            if let recipe {
                let document = try YAMLLoader.load(contentsOf: recipe.url)
                let plan = try LaunchPlan.make(recipe: document, engines: engines, bottles: bottles,
                                               system: .probe(), bottleName: bottle.name)
                if !RecipeLibrary.applied(in: bottle).contains(recipe.id) {
                    try Self.setUp(recipe, in: bottle, game: game, log: log)
                }
                var options = Launcher.Options()
                // The dashboard should not sit on one task for five minutes.
                options.watchSeconds = 90
                if case .steamApp = plan.target {
                    // The options somebody typed for this game, which start out
                    // as the recipe's own.
                    options.steamArguments = arguments
                    options.environment = Self.playEnvironment(for: .steam)
                }
                if case .mainProcessNotSeen(let seconds) = try Launcher(plan: plan, options: options, log: log).run() {
                    throw AppError(String(localized: "\(game.name) did not show up within \(seconds) seconds. It may still be starting; if nothing appears, try again."))
                }
                return
            }
            guard let appID = game.steamAppID else {
                throw AppError(String(localized: "Amphora does not know how to start \(game.name) yet."))
            }
            // No recipe means nobody has said how this game should draw, and
            // Wine's own Direct3D 11 cannot on this Mac. Set it up once, the
            // first time it is started.
            let prepared = try StoreInstaller.prepareGraphics(for: game, in: bottle, log: log)
            if !prepared.isEmpty { log("graphics ready for \(prepared.joined(separator: ", "))") }
            try StoreInstaller.open(.steam, in: bottle, arguments: ["-applaunch", String(appID)] + arguments,
                                    environment: Self.playEnvironment(for: .steam), log: log)
        }
    }

    /// Reads what the client left behind and says where it stopped. Changes
    /// nothing, so it is safe to press at any time.
    func installRosetta() {
        perform(String(localized: "Installing Apple's translator")) { log in
            try Rosetta.install(log: log)
        }
    }

    /// Runs a setup file the user downloaded, in a bottle. It is waited on,
    /// because the answer to "did it install" is its exit status.
    /// Starts a program already inside a bottle and returns; its output goes to
    /// a log file there. For anything installed outside a store, which is why no
    /// recipe names it.
    /// Deletes a game's files and the store's record that it is installed. The
    /// view shows what goes first; this is the yes.
    func removeGame(_ game: InstalledGame, in bottle: Bottle) {
        perform(String(localized: "Deleting \(game.name)")) { log in
            try GameRemoval.remove(game, in: bottle, confirmed: true, log: log)
        }
    }

    /// Deletes a bottle and everything in it. The confirmation happens in the
    /// view, which shows what `BottleManager.contents` found first.
    // MARK: - Recipes

    func recipe(for game: InstalledGame) -> RecipeLibrary.Entry? {
        recipes.first { $0.matches(game) }
    }

    func isApplied(_ recipe: RecipeLibrary.Entry, in bottle: Bottle) -> Bool {
        appliedRecipes[bottle.url.path]?.contains(recipe.id) ?? false
    }

    /// Writes a recipe from what this bottle holds, into Amphora's own recipes
    /// folder, where the next refresh picks it up.
    /// Puts back what the recipe replaced, from what apply wrote down.
    func undoRecipe(_ recipe: RecipeLibrary.Entry, in bottle: Bottle) {
        perform(String(localized: "Undoing the set-up"), windows: true) { log in
            let engine = try StoreInstaller.engine(for: bottle)
            let undone = try RecipeApplier.undo(recipeID: recipe.id, bottle: bottle, engine: engine, log: log)
            log("undone   \(undone) change(s)")
        }
    }

    /// Verifies the recipe first, for the same reason the CLI does: checking a
    /// machine against a malformed recipe produces confident nonsense.
    func applyRecipe(_ recipe: RecipeLibrary.Entry, to bottle: Bottle, game: InstalledGame) {
        perform(String(localized: "Setting up \(game.name)"), windows: true) { log in
            try Self.setUp(recipe, in: bottle, game: game, log: log)
        }
    }

    nonisolated private static func setUp(_ recipe: RecipeLibrary.Entry, in bottle: Bottle, game: InstalledGame,
                                          log: @escaping @Sendable (String) -> Void) throws {
        let report = RecipeVerifier().verify(fileAt: recipe.url)
        guard report.errors.isEmpty else {
            // The settings file for this game is not sound, so nothing is
            // written. The detail is for the log, not for the sentence.
            log(report.errors.map { "\($0.location): \($0.message)" }.joined(separator: "; "))
            throw AppError(String(localized: "Amphora's settings for \(game.name) did not check out, so nothing was changed."))
        }
        let document = try YAMLLoader.load(contentsOf: recipe.url)
        let engine = try StoreInstaller.engine(for: bottle)
        let plan = try RecipeApplier.plan(recipe: document, bottle: bottle, engine: engine,
                                          game: game, system: .probe())
        for note in plan.notes { log("note     \(note)") }
        let applied = try RecipeApplier.apply(plan, bottle: bottle, engine: engine, log: log)
        log("applied  \(applied) change(s)")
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
            lastFailure = Failure(title: String(localized: "Adding \(game.name) to the Desktop"),
                                  detail: String(localized: "Amphora does not know how to start \(game.name) yet."))
            return
        }
        let art = GameArt.artOnDisk(for: game, bottles: amphoraBottles)
        let name = game.name
        let bundle = Bundle.main.bundleURL
        perform(String(localized: "Adding \(game.name) to the Desktop")) { log in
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

    /// True when this copy could be started right now: its store's client is in
    /// the same place and somebody is signed into it there.
    func canStart(_ game: InstalledGame, in bottle: Bottle) -> Bool {
        let id = game.store == .steam ? StoreClient.steam.id : StoreClient.epic.id
        guard let store = StoreClient.named(id),
              StoreInstaller.installedClient(store, in: bottle) != nil else { return false }
        return accounts.contains { status in
            guard status.store == id, status.bottleName == bottle.name else { return false }
            if case .signedIn = status.state { return true }
            return false
        }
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
            // Which copy to use is not a question to put to anyone. The one
            // that can actually start the game wins: a copy in a place whose
            // store client is there and still remembers a sign-in. A copy sat
            // in a place nobody has signed into cannot start anything, however
            // tidy it is.
            let chosen = copies.first { $0.bottle.name == gameSettings[key]?.preferredBottle }
                ?? copies.first { canStart($0.game, in: $0.bottle) }
                ?? copies.first { copy in
                    guard let entry = recipe(for: copy.game) else { return false }
                    return isApplied(entry, in: copy.bottle)
                }
                ?? first
            return GameEntry(key: key, copies: copies, current: chosen)
        }
    }
}

