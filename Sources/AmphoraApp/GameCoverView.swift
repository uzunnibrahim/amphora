import AmphoraKit
import AppKit
import SwiftUI

/// A game's own store art, in the shape Steam's header is drawn in.
///
/// The art is looked for in the bottles first, because the client has usually
/// already cached it there, and only fetched from the store's CDN when no
/// bottle holds it. A fetched copy is kept, so it is fetched once.
struct GameCover: View {
    let game: InstalledGame
    let bottles: [Bottle]
    var width: CGFloat = 104

    @State private var image: NSImage?

    private var height: CGFloat { width * 215 / 460 }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: game.store == .steam ? "gamecontroller" : "bag")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.quaternary))
        .task(id: game.steamAppID) { await load() }
    }

    private func load() async {
        guard let appID = game.steamAppID else { return }
        let paths = bottles
        if let local = await Task.detached(priority: .utility, operation: {
            GameArt.steamArtInBottles(appID: appID, bottles: paths)
        }).value, let loaded = NSImage(contentsOf: local) {
            image = loaded
            return
        }

        let cached = GameArt.cachedCopy(appID: appID)
        if let loaded = NSImage(contentsOf: cached) {
            image = loaded
            return
        }
        guard let data = try? await URLSession.shared.data(from: GameArt.steamHeaderURL(appID: appID)).0,
              let loaded = NSImage(data: data) else { return }
        try? FileManager.default.createDirectory(at: cached.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: cached)
        image = loaded
    }
}
