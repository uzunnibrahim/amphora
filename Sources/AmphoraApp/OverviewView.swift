import AmphoraKit
import SwiftUI

struct OverviewView: View {
    let model: AppModel

    var body: some View {
        Form {
            if let s = model.system {
                Section("This Mac") {
                    LabeledContent("Chip", value: s.cpuBrand ?? "—")
                    LabeledContent("Memory", value: "\(s.memoryGiB) GB")
                    LabeledContent("macOS", value: s.macOSVersion)
                    LabeledContent("Free disk", value: s.freeDiskBytes.map(Self.gib) ?? "—")
                    LabeledContent("Rosetta 2") {
                        StatusLabel(ok: s.rosettaInstalled, text: s.rosettaInstalled ? "Installed" : "Not installed")
                    }
                }
            } else {
                Section { ProgressView() }
            }

            Section("Engines") {
                if model.engines.isEmpty {
                    Text("No engine installed yet.").foregroundStyle(.secondary)
                }
                ForEach(model.engines, id: \.appURL) { engine in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(engine.name).font(.headline)
                            Spacer()
                            Text(engine.engineVersion ?? engine.bundleVersion ?? "—").foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            ForEach(engine.graphics.filter { $0.present == true }, id: \.stack) { component in
                                Text(component.stack.uppercased())
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Bottles") {
                if model.bottles.isEmpty {
                    Text("No bottles yet.").foregroundStyle(.secondary)
                }
                ForEach(model.bottles, id: \.url) { bottle in
                    HStack {
                        Image(systemName: bottle.kind == .amphora ? "cube.box" : "cube")
                        VStack(alignment: .leading) {
                            Text(bottle.name).font(.headline)
                            Text(bottle.engineID ?? bottle.template ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(bottle.games.count) games").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Overview")
        .overlay(alignment: .topTrailing) {
            if model.isRefreshing { ProgressView().padding() }
        }
    }

    static func gib(_ bytes: Int64) -> String {
        String(format: "%.0f GB", Double(bytes) / 1_073_741_824)
    }
}

struct StatusLabel: View {
    let ok: Bool
    let text: LocalizedStringKey

    var body: some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(ok ? .green : .orange)
    }
}
