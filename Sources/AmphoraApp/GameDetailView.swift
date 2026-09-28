import AmphoraKit
import SwiftUI

/// One game, opened. Big artwork, one button that matters, and the two or three
/// things somebody might actually want to do with it.
struct GameDetail: View {
    let model: AppModel
    let entry: AppModel.GameEntry
    let running: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var showsMore = false
    @State private var arguments = ""

    private var game: InstalledGame { entry.game }
    private var recipe: RecipeLibrary.Entry? { model.recipe(for: game) }
    private var prepared: Bool { recipe.map { model.isApplied($0, in: entry.bottle) } ?? false }
    private var canPlay: Bool { game.store == .steam || recipe != nil }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                GameCover(game: game, bottles: model.amphoraBottles, width: 520)
                    .frame(maxWidth: .infinity)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: game.name)
                        .font(.title2.weight(.bold)).foregroundStyle(.white)
                        .lineLimit(2)
                    Text(verbatim: summary)
                        .font(.caption).foregroundStyle(.white.opacity(0.75))
                }
                .padding(18)
            }
            .frame(height: 243)
            .clipped()

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    if canPlay {
                        Button {
                            if game.store == .steam { model.setLaunchArguments(arguments, for: game) }
                            model.play(game, in: entry.bottle)
                            dismiss()
                        } label: {
                            Label(running ? "Running" : "Play", systemImage: running ? "waveform" : "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.busyTask != nil || running || game.downloadIncomplete)
                    }
                    Button {
                        model.addToDesktop(game, in: entry.bottle)
                    } label: {
                        Label("Add to Desktop", systemImage: "square.and.arrow.down.on.square")
                    }
                    .controlSize(.large)
                    .disabled(model.busyTask != nil)
                }

                if game.downloadIncomplete {
                    Notice(icon: "arrow.down.circle", tint: .orange,
                           text: String(localized: "This game has not finished downloading. Open its store and let it finish."))
                } else if let recipe {
                    if prepared {
                        Notice(icon: "checkmark.seal.fill", tint: .green,
                               text: String(localized: "Amphora has set this game up for your Mac."))
                    } else {
                        HStack {
                            Notice(icon: "wand.and.stars", tint: .accentColor,
                                   text: String(localized: "This game needs a few settings before it runs well here."))
                            Spacer()
                            Button("Set up") { model.applyRecipe(recipe, to: entry.bottle, game: game) }
                                .disabled(model.busyTask != nil)
                        }
                    }
                }

                DisclosureGroup(isExpanded: $showsMore) {
                    VStack(alignment: .leading, spacing: 10) {
                        if game.store == .steam {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Start-up options").font(.caption.weight(.semibold))
                                TextField("", text: $arguments, prompt: Text(verbatim: "--example"))
                                    .textFieldStyle(.roundedBorder)
                                Text("Passed on to the game when it starts. Leave it alone unless you know you need it.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if entry.copies.count > 1 {
                            Picker("Copy", selection: Binding(
                                get: { entry.bottle.name },
                                set: { model.setPreferredBottle($0, for: game) }
                            )) {
                                ForEach(entry.copies, id: \.bottle.url) { copy in
                                    Text(verbatim: copy.bottle.name).tag(copy.bottle.name)
                                }
                            }
                            Text("This game is installed more than once. Amphora uses the one chosen here.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if let recipe, prepared {
                            Button("Undo the set-up", role: .destructive) {
                                model.undoRecipe(recipe, in: entry.bottle)
                            }
                            .disabled(model.busyTask != nil)
                        }
                        Button("Show game files") {
                            NSWorkspace.shared.activateFileViewerSelecting([game.installURL].compactMap { $0 })
                        }
                        .disabled(game.installURL == nil)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("More").font(.callout)
                }
            }
            .padding(20)
        }
        .frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .padding(6)
                    .background(.black.opacity(0.45), in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(12)
        }
        .onAppear { arguments = model.settings(for: game).launchArguments.joined(separator: " ") }
    }

    private var summary: String {
        var parts = [game.store == .steam ? "Steam" : "Epic Games"]
        if let size = game.sizeBytes { parts.append(String(format: "%.0f GB", Double(size) / 1_073_741_824)) }
        return parts.joined(separator: " · ")
    }
}

/// A one-line status with an icon, the shape this app uses for "here is where
/// things stand" rather than a wall of explanation.
struct Notice: View {
    let icon: String
    let tint: Color
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: icon).foregroundStyle(tint)
        }
        .labelStyle(.titleAndIcon)
    }
}
