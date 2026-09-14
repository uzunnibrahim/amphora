import AmphoraKit
import Foundation
import Observation

/// Everything the dashboard shows, read from the same AmphoraKit calls the CLI
/// uses. Probes run off the main thread; results land on it.
@MainActor
@Observable
final class AppModel {
    private(set) var system: SystemInfo?
    private(set) var engines: [EngineInstall] = []
    private(set) var bottles: [Bottle] = []
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?

    var amphoraBottles: [Bottle] { bottles.filter { $0.kind == .amphora } }
    var installedGames: [(bottle: Bottle, game: InstalledGame)] {
        amphoraBottles.flatMap { b in b.games.map { (b, $0) } }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let (system, engines, bottles) = await Task.detached(priority: .userInitiated) {
            (SystemInfo.probe(), EngineProbe.probe(), BottleScanner.scanAll())
        }.value
        self.system = system
        self.engines = engines
        self.bottles = bottles
        lastRefresh = Date()
        isRefreshing = false
    }
}
