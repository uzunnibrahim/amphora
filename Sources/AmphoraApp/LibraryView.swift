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
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(title: "My Games",
                           subtitle: "Everything installed on this Mac. Click one to play it.") {
                    if !entries.isEmpty {
                        Text(verbatim: String(format: String(localized: "%lld games"), entries.count))
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Palette.moon.opacity(0.14), in: Capsule())
                            .foregroundStyle(Palette.moon)
                    }
                }

                if entries.isEmpty {
                    EmptyLibrary(model: model)
                        .frame(maxWidth: .infinity, minHeight: 340)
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
        }
        .background(Palette.backdrop)
        .navigationTitle("My Games")
        .sheet(item: Binding(
            get: { model.gameEntries.first { $0.id == opened } },
            set: { if $0 == nil { opened = nil } }
        )) { entry in
            GameDetail(model: model, entry: entry, running: isRunning(entry))
        }
    }
}

private struct EmptyLibrary: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Palette.moss.opacity(0.18)).frame(width: 96, height: 96)
                Image(systemName: "tent.fill")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Palette.ember)
            }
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
    @State private var confirmingDelete = false
    @State private var deletePrompt = ""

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
            .shadow(color: Palette.ember.opacity(hovering ? 0.30 : 0), radius: hovering ? 18 : 0, y: 7)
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
        .contextMenu {
            Button("Open") { open() }
            Divider()
            Button("Delete game…", role: .destructive) {
                DeletePrompt.ask(about: entry) { deletePrompt = $0; confirmingDelete = true }
            }
            .disabled(model.busyTask != nil)
        }
        .confirmationDialog("Delete this game?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { model.removeGame(entry.game, in: entry.bottle) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: deletePrompt)
        }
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

/// What the confirmation says before a game's files go. Reading the size takes
/// a walk over the folder, so it happens once, when the question is asked, and
/// off the main thread -- not inside the dialog's message, which SwiftUI builds
/// again every time the view around it is drawn.
enum DeletePrompt {
    @MainActor
    static func ask(about entry: AppModel.GameEntry, then show: @escaping @MainActor (String) -> Void) {
        let game = entry.game, bottle = entry.bottle
        Task { @MainActor in
            show(await Task.detached(priority: .userInitiated) { text(for: game, in: bottle) }.value)
        }
    }

    nonisolated static func text(for game: InstalledGame, in bottle: Bottle) -> String {
        let held = GameRemoval.contents(of: game, in: bottle)
        let gib = Double(held.sizeBytes) / 1_073_741_824
        return String(format: String(localized: "%@ and the %.1f GB it takes up will be deleted from this Mac. You can install it again from its store."),
                      game.name, gib)
    }
}
