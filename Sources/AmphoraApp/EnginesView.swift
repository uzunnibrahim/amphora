import AmphoraKit
import SwiftUI

struct EnginesView: View {
    let model: AppModel
    @State private var newBottleName = ""
    @State private var engineID = ""

    var body: some View {
        let receipts = model.installedEngineReceipts
        Form {
            Section {
                if model.engines.isEmpty {
                    Text("No engine installed yet.").foregroundStyle(.secondary)
                }
                ForEach(model.engines, id: \.appURL) { engine in
                    LabeledContent(engine.name, value: engine.engineVersion ?? engine.bundleVersion ?? "—")
                }
            } header: {
                Text("Installed engines")
            }

            Section {
                ForEach(EngineCatalog.pinned, id: \.id) { release in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(release.backend) \(release.version)")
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
                    LabeledContent(bottle.name, value: bottle.engineID ?? "—")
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
            } header: {
                Text("Bottles")
            }

            ActivitySection(model: model)
        }
        .formStyle(.grouped)
        .navigationTitle("Engines & Bottles")
        .onAppear {
            if engineID.isEmpty { engineID = receipts.first(where: { $0.backend == "whiskywine" })?.id ?? receipts.first?.id ?? "" }
        }
    }
}
