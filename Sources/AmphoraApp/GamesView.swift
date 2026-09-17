import AmphoraKit
import SwiftUI

struct GamesView: View {
    let model: AppModel

    /// Executables that mean the game itself is running, verified per game.
    private static let knownExecutables: [String: [String]] = ["steam:292030": ["witcher3.exe"]]

    private struct Row: Identifiable {
        let bottle: Bottle
        let game: InstalledGame
        var id: String { bottle.url.path + "|" + GameSettingsStore.key(for: game) }
    }

    var body: some View {
        let rows = model.amphoraBottles.flatMap { b in b.games.map { Row(bottle: b, game: $0) } }
        Form {
            if rows.isEmpty {
                Section {
                    Text("No games yet. Open a store client from the Stores screen and install one there.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(rows) { row in
                    GameRow(model: model, bottle: row.bottle, game: row.game,
                            running: (Self.knownExecutables[GameSettingsStore.key(for: row.game)] ?? [])
                                .contains { model.runningExecutables.contains($0) })
                }
            }
            ActivitySection(model: model)
        }
        .formStyle(.grouped)
        .navigationTitle("Games")
    }
}

/// One game: its art, its name, and the button that starts it. Everything else
/// is behind the chevron, because a shelf of games is for picking one, not for
/// reading about all of them.
private struct GameRow: View {
    let model: AppModel
    let bottle: Bottle
    let game: InstalledGame
    let running: Bool

    @State private var expanded = false
    @State private var arguments = ""
    @State private var executable = ""

    private var recipe: RecipeLibrary.Entry? { model.recipe(for: game) }
    private var applied: Bool { recipe.map { model.isApplied($0, in: bottle) } ?? false }

    private var canPlay: Bool { game.store == .steam || recipe != nil }

    private var subtitle: String {
        var parts = [bottle.name]
        if let size = game.sizeBytes {
            parts.append(String(format: "%.1f GB", Double(size) / 1_073_741_824))
        }
        if game.downloadIncomplete { parts.append("download not finished") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                GameCover(game: game, bottles: model.amphoraBottles)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: game.name).font(.headline)
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if running {
                    Label("Running", systemImage: "circle.fill")
                        .foregroundStyle(.green).labelStyle(.iconOnly)
                        .help("Running")
                }
                if canPlay {
                    Button {
                        if game.store == .steam { model.setLaunchArguments(arguments, for: game) }
                        model.play(game, in: bottle)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busyTask != nil || game.downloadIncomplete || running)
                }
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .buttonStyle(.borderless)
                .help("Details")
            }

            if expanded { details }
        }
        .padding(.vertical, 4)
        .onAppear { arguments = model.settings(for: game).launchArguments.joined(separator: " ") }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            LabeledContent("Store", value: game.store == .steam ? "Steam" : "Epic Games")
            LabeledContent("Bottle", value: bottle.name)

            if let recipe {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(applied ? "Recipe applied" : "Recipe available",
                              systemImage: applied ? "checkmark.seal" : "doc.text")
                            .foregroundStyle(applied ? Color.green : Color.primary)
                        HStack(spacing: 6) {
                            Text(verbatim: recipe.id)
                            if recipe.unverifiedCount > 0 {
                                Text("\(recipe.unverifiedCount) unverified claim(s)")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if applied {
                        Button("Undo") { model.undoRecipe(recipe, in: bottle) }
                            .disabled(model.busyTask != nil)
                    }
                    Button(applied ? "Apply again" : "Apply") {
                        model.applyRecipe(recipe, to: bottle, game: game)
                    }
                    .disabled(model.busyTask != nil)
                }
                Text("Applying writes what the recipe describes into this bottle: DLL overrides, the graphics stack, and where a game needs it one named value in the game's own config. Whatever it replaces is kept beside it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Label("No recipe for this game yet", systemImage: "doc.badge.plus")
                    Spacer()
                    Button("Write one from this bottle") { model.exportRecipe(for: game, in: bottle) }
                        .disabled(model.busyTask != nil)
                }
                Text("Reads this bottle — its engine, the overrides for this game's executables, the graphics stack in it, and anything changed in the game's own config — and writes a recipe from that. What reading cannot prove is marked unverified in the file.")
                    .font(.caption).foregroundStyle(.secondary)
                if game.store != .steam {
                    Text("A game outside Steam is started the way its recipe says, so it needs one before it can be played.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if game.store == .steam {
                TextField("Launch options", text: $arguments)
                    .onSubmit { model.setLaunchArguments(arguments, for: game) }
                Text("Passed to the game through Steam. Press Return to save.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            DisclosureGroup("Graphics") {
                TextField("Game executable, e.g. witcher3.exe", text: $executable)
                Button("Use DXVK for this executable") {
                    model.enableDXVK(executable: executable.trimmingCharacters(in: .whitespaces), in: bottle)
                }
                .disabled(model.busyTask != nil || !executable.lowercased().hasSuffix(".exe"))
                Text("Wine's own Direct3D 11 cannot create a device on current macOS, so a D3D11 game needs DXVK. D3D12 games are not covered.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
