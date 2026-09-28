import AmphoraKit
import SwiftUI

/// The shelf: the games on this Mac, as their own artwork, and one button that
/// starts them. Everything Amphora had to do to make a game run is Amphora's
/// business, not the shelf's.
struct LibraryView: View {
    let model: AppModel
    @State private var opened: AppModel.GameEntry.ID?

    private static let columns = [GridItem(.adaptive(minimum: 208, maximum: 260), spacing: 20)]

    /// Executables that mean the game itself is running, verified per game.
    private static let knownExecutables: [String: [String]] = ["steam:292030": ["witcher3.exe"]]

    private func isRunning(_ entry: AppModel.GameEntry) -> Bool {
        (Self.knownExecutables[entry.key] ?? []).contains { model.runningExecutables.contains($0) }
    }

    var body: some View {
        let entries = model.gameEntries
        ScrollView {
            if entries.isEmpty {
                EmptyLibrary(model: model)
                    .frame(maxWidth: .infinity, minHeight: 420)
            } else {
                LazyVGrid(columns: Self.columns, spacing: 24) {
                    ForEach(entries) { entry in
                        GameCard(model: model, entry: entry, running: isRunning(entry)) {
                            opened = entry.id
                        }
                    }
                }
                .padding(28)
            }
        }
        .background(BackdropView())
        .navigationTitle("My Games")
        .sheet(item: Binding(
            get: { model.gameEntries.first { $0.id == opened } },
            set: { if $0 == nil { opened = nil } }
        )) { entry in
            GameDetail(model: model, entry: entry, running: isRunning(entry))
        }
    }
}

/// A soft wash behind the grid, so a window of cover art does not sit on flat
/// grey. It follows the appearance rather than fixing a colour.
private struct BackdropView: View {
    var body: some View {
        LinearGradient(colors: [Color(nsColor: .windowBackgroundColor),
                                Color(nsColor: .underPageBackgroundColor)],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

private struct EmptyLibrary: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No games yet").font(.title2.weight(.semibold))
            Text("Add a store, sign in there, and the games you install will show up here.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(40)
    }
}

/// One game: its artwork, its name, and Play when the pointer is on it.
private struct GameCard: View {
    let model: AppModel
    let entry: AppModel.GameEntry
    let running: Bool
    let open: () -> Void

    @State private var hovering = false

    private var canPlay: Bool { entry.game.store == .steam || model.recipe(for: entry.game) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                GameCover(game: entry.game, bottles: model.amphoraBottles, width: 260)
                    .frame(maxWidth: .infinity)
                if hovering || running {
                    Color.black.opacity(0.42)
                    if running {
                        Label("Running", systemImage: "waveform")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                    } else if canPlay {
                        Button(action: play) {
                            Label("Play", systemImage: "play.fill")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.busyTask != nil || entry.game.downloadIncomplete)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
            .shadow(color: .black.opacity(hovering ? 0.22 : 0.10), radius: hovering ? 14 : 6, y: hovering ? 6 : 3)
            .scaleEffect(hovering ? 1.015 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.game.name)
                    .font(.headline).lineLimit(1)
                Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: hovering)
        .onTapGesture(perform: open)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var subtitle: String {
        if entry.game.downloadIncomplete { return String(localized: "Download not finished") }
        if let size = entry.game.sizeBytes {
            return String(format: "%.0f GB", Double(size) / 1_073_741_824)
        }
        return entry.game.store == .steam ? "Steam" : "Epic Games"
    }

    private func play() {
        model.play(entry.game, in: entry.bottle)
    }
}
