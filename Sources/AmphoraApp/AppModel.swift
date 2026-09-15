import AmphoraKit
import Foundation
import Observation

struct ActivityEntry: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let text: String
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

    var amphoraBottles: [Bottle] { bottles.filter { $0.kind == .amphora } }
    var installedEngineReceipts: [EngineReceipt] { EngineReceipt.installed().map(\.receipt) }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let snapshot = await Task.detached(priority: .userInitiated) {
            let bottles = BottleScanner.scanAll()
            return (SystemInfo.probe(), EngineProbe.probe(), bottles, AccountScanner.scan(bottles: bottles),
                    Set(WineProcesses.list().map { $0.exeName.lowercased() }))
        }.value
        system = snapshot.0
        engines = snapshot.1
        bottles = snapshot.2
        accounts = snapshot.3
        runningExecutables = snapshot.4
        lastRefresh = Date()
        isRefreshing = false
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
    }

    /// Hands `-applaunch <appid> <arguments>` to the bottle's Steam client, which
    /// passes the arguments on to the game (verified with The Witcher 3).
    func playSteamGame(_ game: InstalledGame, in bottle: Bottle) {
        guard let appID = game.steamAppID else { return }
        let arguments = settings(for: game).launchArguments
        perform("Play \(game.name)") { log in
            try StoreInstaller.open(.steam, in: bottle, arguments: ["-applaunch", String(appID)] + arguments, log: log)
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

    // MARK: - Game settings

    func settings(for game: InstalledGame) -> GameSettings {
        GameSettingsStore.settings(for: game, in: gameSettings)
    }

    func setLaunchArguments(_ text: String, for game: InstalledGame) {
        gameSettings[GameSettingsStore.key(for: game)] = GameSettings(
            launchArguments: text.split(separator: " ").map(String.init))
        do {
            try GameSettingsStore.save(gameSettings)
        } catch {
            log("✗ could not save launch arguments: \(error)")
        }
    }
}

