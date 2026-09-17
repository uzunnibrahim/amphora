import AmphoraKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StoresView: View {
    let model: AppModel
    @AppStorage("steamFPSCounter") private var fpsCounter = false
    /// Path of the bottle a new client goes into.
    @State private var target = ""

    /// One store client in one bottle. A row per bottle per store filled the
    /// screen with buttons for clients nobody had installed, so the ones that
    /// exist are listed and the rest is one picker.
    private struct InstalledClient: Identifiable {
        let bottle: Bottle
        let store: StoreClient
        var id: String { "\(bottle.url.path)|\(store.id)" }
    }

    private var installed: [InstalledClient] {
        model.amphoraBottles.flatMap { bottle in
            StoreClient.all.compactMap { store in
                StoreInstaller.installedClient(store, in: bottle) == nil
                    ? nil : InstalledClient(bottle: bottle, store: store)
            }
        }
    }

    private var chosen: Bottle? { model.amphoraBottles.first { $0.url.path == target } }

    var body: some View {
        Form {
            Section {
                if model.amphoraBottles.isEmpty {
                    Text("Create a bottle first on the Engines & Bottles screen.").foregroundStyle(.secondary)
                } else if installed.isEmpty {
                    Text("No store client installed yet.").foregroundStyle(.secondary)
                }
                ForEach(installed) { row in
                    HStack {
                        Image(systemName: row.store.id == "steam" ? "gamecontroller" : "bag")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.store.displayName)
                            Text(verbatim: "\(row.bottle.name) · \(row.bottle.engineID ?? "—")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Check") { model.diagnose(row.store, in: row.bottle) }
                        Button("Open") {
                            let env = row.store.id == "steam" && fpsCounter ? ["DXVK_HUD": "fps"] : [:]
                            model.openStore(row.store, in: row.bottle, environment: env)
                        }
                    }
                    .disabled(model.busyTask != nil)
                }
            } header: {
                Text("Store clients")
            }

            if !model.amphoraBottles.isEmpty {
                Section {
                    Picker("Bottle", selection: $target) {
                        ForEach(model.amphoraBottles, id: \.url) { bottle in
                            Text(verbatim: bottle.name).tag(bottle.url.path)
                        }
                    }
                    HStack {
                        ForEach(StoreClient.all, id: \.id) { store in
                            let already = chosen.map { StoreInstaller.installedClient(store, in: $0) != nil } ?? true
                            Button(store.displayName) {
                                if let chosen { model.installStore(store, into: chosen) }
                            }
                            .disabled(already || model.busyTask != nil)
                        }
                    }
                } header: {
                    Text("Add a client")
                }
            }

            if let chosen {
                Section {
                    HStack {
                        Button("Install a setup file…") {
                            if let file = Self.pick(message: "Choose the .exe or .msi you downloaded",
                                                    extensions: WindowsProgram.runnableExtensions,
                                                    startingAt: Self.downloadsFolder) {
                                model.installProgram(file, into: chosen)
                            }
                        }
                        Button("Start a program…") {
                            if let file = Self.pick(message: "Choose a program inside \(chosen.name)",
                                                    extensions: ["exe"],
                                                    startingAt: chosen.url.appendingPathComponent("drive_c")) {
                                model.startProgram(file, in: chosen)
                            }
                        }
                    }
                    .disabled(model.busyTask != nil)
                    Text("For a game or a program that did not come from a store. The installer opens its own window inside the bottle and you answer it there. Amphora's game list reads the stores' own manifests, so a program installed this way is started from here rather than from the Games screen.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Something you downloaded")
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
        .onAppear {
            if chosen == nil { target = model.amphoraBottles.first?.url.path ?? "" }
        }
    }

    static var downloadsFolder: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    /// One file, with the panel opened where the file is likely to be.
    static func pick(message: String, extensions: [String], startingAt: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = startingAt
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        return panel.runModal() == .OK ? panel.url : nil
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
