import AmphoraKit
import SwiftUI

struct GamesView: View {
    let model: AppModel

    /// Executables that mean the game itself is running, verified per game.
    private static let knownExecutables: [String: [String]] = ["steam:292030": ["witcher3.exe"]]

    var body: some View {
        let entries = model.gameEntries
        Form {
            if entries.isEmpty {
                Section {
                    Text("No games yet. Open a store client from the Stores screen and install one there.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(entries) { entry in
                    GameRow(model: model, entry: entry,
                            running: (Self.knownExecutables[entry.key] ?? [])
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
    let entry: AppModel.GameEntry
    let running: Bool

    @State private var expanded = false
    @State private var arguments = ""
    @State private var executable = ""

    private var game: InstalledGame { entry.game }
    private var bottle: Bottle { entry.bottle }

    private var recipe: RecipeLibrary.Entry? { model.recipe(for: game) }
    private var applied: Bool { recipe.map { model.isApplied($0, in: bottle) } ?? false }

    private var canPlay: Bool { game.store == .steam || recipe != nil }

    private var subtitle: String {
        var parts = [bottle.name]
        if entry.copies.count > 1 {
            parts.append(String(format: String(localized: "%lld copies"), entry.copies.count))
        }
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
            if entry.copies.count > 1 {
                // The same game in more than one bottle is one game with two
                // copies. Which one Play, Apply and the Desktop shortcut act on
                // is a choice, and it is remembered.
                Picker("Copy", selection: Binding(
                    get: { bottle.name },
                    set: { model.setPreferredBottle($0, for: game) }
                )) {
                    ForEach(entry.copies, id: \.bottle.url) { copy in
                        Text(verbatim: copy.bottle.name).tag(copy.bottle.name)
                    }
                }
                Text("This game is installed in more than one bottle. Everything on this screen uses the one chosen here.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                LabeledContent("Bottle", value: bottle.name)
            }

            HStack {
                Button("Put on the Desktop") { model.addToDesktop(game, in: bottle) }
                    .disabled(model.busyTask != nil)
                Spacer()
            }
            Text("Makes a shortcut on your Desktop with the game's own artwork. Opening it starts the game the same way Play does; deleting it changes nothing else.")
                .font(.caption).foregroundStyle(.secondary)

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
