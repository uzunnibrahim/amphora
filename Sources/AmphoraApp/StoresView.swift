import AmphoraKit
import SwiftUI

struct StoresView: View {
    let model: AppModel
    @AppStorage("steamFPSCounter") private var fpsCounter = false

    var body: some View {
        Form {
            if model.amphoraBottles.isEmpty {
                Section {
                    Text("Create a bottle first on the Engines & Bottles screen.").foregroundStyle(.secondary)
                }
            }
            ForEach(model.amphoraBottles, id: \.url) { bottle in
                Section {
                    ForEach(StoreClient.all, id: \.id) { store in
                        let installed = StoreInstaller.installedClient(store, in: bottle) != nil
                        HStack {
                            Image(systemName: store.id == "steam" ? "gamecontroller" : "bag")
                            Text(store.displayName)
                            Spacer()
                            if installed {
                                Button("Check") { model.diagnose(store, in: bottle) }
                                Button("Open") {
                                    let env = store.id == "steam" && fpsCounter ? ["DXVK_HUD": "fps"] : [:]
                                    model.openStore(store, in: bottle, environment: env)
                                }
                            } else {
                                Button("Install") { model.installStore(store, into: bottle) }
                            }
                        }
                        .disabled(model.busyTask != nil)
                    }
                } header: {
                    Text(bottle.name)
                } footer: {
                    Text("Engine: \(bottle.engineID ?? "—")")
                }
            }

            Section {
                Toggle("Frame-rate counter in DXVK games", isOn: $fpsCounter)
                Text("Starts Steam with DXVK's own counter, which games like The Witcher 3 then draw in their corner. It only takes effect when Steam is not already running.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Opening a client applies the launcher fixes first: DXVK for its interface, per-app DLL overrides, the Chromium sandbox settings Wine needs and, for the Epic launcher, Epic Online Services. Amphora installs only official store installers and never stores passwords.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Options")
            }

            ActivitySection(model: model)
        }
        .formStyle(.grouped)
        .navigationTitle("Stores")
    }
}

struct ActivitySection: View {
    let model: AppModel

    var body: some View {
        Section {
            if let busy = model.busyTask {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(busy)
                }
            }
            if model.activity.isEmpty {
                Text("Nothing has run yet.").foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.activity.suffix(300)) { entry in
                                Text(entry.text)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(entry.id)
                            }
                        }
                    }
                    .frame(height: 180)
                    .onChange(of: model.activity.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
        } header: {
            Text("Activity")
        }
    }
}
