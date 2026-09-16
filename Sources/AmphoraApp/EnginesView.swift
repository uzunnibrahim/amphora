import AmphoraKit
import SwiftUI

struct EnginesView: View {
    let model: AppModel
    @State private var newBottleName = ""
    @State private var engineID = ""
    /// The bottle a delete was asked for, held while the confirmation is up.
    @State private var pendingDelete: Bottle?

    var body: some View {
        let receipts = model.listedEngineReceipts
        Form {
            Section {
                if model.engines.isEmpty {
                    Text("No engine installed yet.").foregroundStyle(.secondary)
                }
                ForEach(model.listedEngines, id: \.appURL) { engine in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: engine.name)
                            Spacer()
                            Text(verbatim: engine.engineVersion ?? engine.bundleVersion ?? "—")
                                .foregroundStyle(.secondary)
                        }
                        // What this engine can draw through, which is what
                        // decides whether a recipe's graphics stack is here.
                        HStack(spacing: 6) {
                            ForEach(engine.graphics.filter { $0.present == true }, id: \.stack) { component in
                                Text(verbatim: component.stack.uppercased())
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                Toggle("Show betas", isOn: Bindable(model).showBetaEngines)
                Text("Beta engines and ones carrying an experimental layer are left out of these lists until you ask for them. A bottle already made with one keeps working either way.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Installed engines")
            }

            Section {
                ForEach(model.listedCatalog, id: \.id) { release in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(release.backend) \(release.version)")
                                if release.prerelease {
                                    Text("Beta")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.orange.opacity(0.2), in: Capsule())
                                }
                            }
                            Text("\(release.size / 1_000_000) MB · sha256 \(String(release.sha256.prefix(12)))…")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if receipts.contains(where: { $0.id == release.id }) {
                            Label("Installed", systemImage: "checkmark").foregroundStyle(.secondary)
                        } else {
                            Button("Install") { model.installEngine(release) }
                                .disabled(model.busyTask != nil)
                        }
                    }
                }
                Text("Every download is refused unless its sha256 matches. Game Porting Toolkit is not offered: its archive contains Apple's D3DMetal, which Amphora does not distribute.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Available engines")
            }

            Section {
                ForEach(model.amphoraBottles, id: \.url) { bottle in
                    LabeledContent(bottle.name) {
                        HStack(spacing: 6) {
                            Text(verbatim: bottle.engineID ?? "—").foregroundStyle(.secondary)
                            if !bottle.games.isEmpty {
                                Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                                Text(verbatim: "\(bottle.games.count)").foregroundStyle(.secondary)
                            }
                            Button {
                                pendingDelete = bottle
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete this bottle")
                            .disabled(model.busyTask != nil)
                        }
                    }
                    if !bottle.linkedHomeFolders.isEmpty {
                        HStack {
                            Label("Linked to your Mac: \(bottle.linkedHomeFolders.joined(separator: ", "))",
                                  systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                            Spacer()
                            Button("Keep inside the bottle") { model.isolateHome(bottle) }
                                .disabled(model.busyTask != nil)
                        }
                    }
                }
                TextField("New bottle name", text: $newBottleName)
                Picker("Engine", selection: $engineID) {
                    ForEach(receipts, id: \.id) { Text($0.id).tag($0.id) }
                }
                Button("Create bottle") {
                    model.createBottle(name: newBottleName.trimmingCharacters(in: .whitespaces), engineID: engineID)
                    newBottleName = ""
                }
                .disabled(newBottleName.trimmingCharacters(in: .whitespaces).isEmpty || engineID.isEmpty || model.busyTask != nil)
                Text("Each bottle keeps its own Desktop, Documents and other user folders, so installers and games do not write into your Mac's folders. Game saves stay in the bottle.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Bottles")
            }

            ActivitySection(model: model)
        }
        .formStyle(.grouped)
        .navigationTitle("Engines & Bottles")
        .confirmationDialog("Delete this bottle?", isPresented: .init(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { bottle in
            Button("Delete \(bottle.name)", role: .destructive) {
                model.removeBottle(bottle)
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { bottle in
            Text(verbatim: Self.whatGoes(with: bottle))
        }
        .onAppear {
            if engineID.isEmpty {
                // A beta engine is never the default; it has to be picked.
                let stable = receipts.filter { !$0.isBeta }
                engineID = stable.first(where: { $0.backend == "whiskywine" })?.id ?? stable.first?.id ?? receipts.first?.id ?? ""
            }
        }
    }

    /// What the confirmation says. A bottle is its own Windows, its store
    /// clients and its games, and all three go at once.
    private static func whatGoes(with bottle: Bottle) -> String {
        let held = BottleManager.contents(of: bottle)
        let gib = Double(held.sizeBytes) / 1_073_741_824
        guard !held.isEmpty else {
            return String(format: "%@ holds %.1f GB and nothing installed. This cannot be undone.", bottle.name, gib)
        }
        let inside = (held.games.map(\.name) + held.clients).joined(separator: ", ")
        return String(format: "%@ holds %.1f GB: %@. Deleting the bottle deletes them too, and this cannot be undone.",
                      bottle.name, gib, inside)
    }
}
