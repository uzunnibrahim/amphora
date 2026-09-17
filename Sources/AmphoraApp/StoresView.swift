import AmphoraKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A store client's tile, in the shape a game's artwork takes, so the two lists
/// read as one. Drawn rather than lifted from the client: a store's logo is its
/// own, and a tile does not need one to say which store it is.
struct StoreTile: View {
    let store: StoreClient
    var width: CGFloat = 104

    private var colours: [Color] {
        store.id == "steam"
            ? [Color(red: 0.16, green: 0.22, blue: 0.31), Color(red: 0.06, green: 0.09, blue: 0.14)]
            : [Color(red: 0.21, green: 0.21, blue: 0.23), Color(red: 0.05, green: 0.05, blue: 0.06)]
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: colours, startPoint: .top, endPoint: .bottom)
            VStack(spacing: 3) {
                Image(systemName: store.id == "steam" ? "gamecontroller.fill" : "bag.fill")
                    .font(.system(size: width * 0.2))
                Text(verbatim: store.displayName)
                    .font(.system(size: width * 0.105, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 6)
        }
        .frame(width: width, height: width * 215 / 460)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.quaternary))
    }
}

struct StoresView: View {
    let model: AppModel
    @AppStorage("steamFPSCounter") private var fpsCounter = false
    /// Path of the bottle a downloaded program goes into.
    @State private var target = ""
    @State private var addingStore = false

    /// One store client in one bottle, oldest first, so the one just added is
    /// the one at the end of the list.
    private struct InstalledClient: Identifiable {
        let bottle: Bottle
        let store: StoreClient
        let installedAt: Date?
        var id: String { "\(bottle.url.path)|\(store.id)" }
    }

    private var installed: [InstalledClient] {
        model.amphoraBottles.flatMap { bottle in
            StoreClient.all.compactMap { store in
                StoreInstaller.installedClient(store, in: bottle) == nil ? nil
                    : InstalledClient(bottle: bottle, store: store,
                                      installedAt: StoreInstaller.installedAt(store, in: bottle))
            }
        }
        .sorted { ($0.installedAt ?? .distantPast) < ($1.installedAt ?? .distantPast) }
    }

    private var chosen: Bottle? { model.amphoraBottles.first { $0.url.path == target } }

    var body: some View {
        Form {
            Section {
                if model.amphoraBottles.isEmpty {
                    Text("Create a bottle first on the Engines & Bottles screen.").foregroundStyle(.secondary)
                } else if installed.isEmpty {
                    Text("No store client yet. Add one with the + button above.").foregroundStyle(.secondary)
                }
                ForEach(installed) { row in
                    HStack(spacing: 12) {
                        StoreTile(store: row.store)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.store.displayName).font(.headline)
                            Text(verbatim: "\(row.bottle.name) · \(row.bottle.engineID ?? "—")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Check") { model.diagnose(row.store, in: row.bottle) }
                        Button {
                            let env = row.store.id == "steam" && fpsCounter ? ["DXVK_HUD": "fps"] : [:]
                            model.openStore(row.store, in: row.bottle, environment: env)
                        } label: {
                            Label("Open", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                    .disabled(model.busyTask != nil)
                }
            } header: {
                Text("Store clients")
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
                        Spacer()
                        Picker("", selection: $target) {
                            ForEach(model.amphoraBottles, id: \.url) { bottle in
                                Text(verbatim: bottle.name).tag(bottle.url.path)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 170)
                    }
                    .disabled(model.busyTask != nil)
                    Text("For a game or a program that did not come from a store. The installer opens its own window inside the bottle and you answer it there. Amphora's game list reads the stores' own manifests, so a program installed this way is started from here rather than from the Games screen.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Something you downloaded")
                }
            }

            Section {
                Text("Opening a client applies the launcher fixes first: DXVK for its interface, per-app DLL overrides, the Chromium sandbox settings Wine needs and, for the Epic launcher, Epic Online Services. Amphora installs each store's own public release installer -- never a client beta -- and never stores passwords.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ActivitySection(model: model)
        }
        .formStyle(.grouped)
        .navigationTitle("Stores")
        .toolbar {
            ToolbarItem {
                Button { addingStore = true } label: { Label("Add a store", systemImage: "plus") }
                    .disabled(model.busyTask != nil || model.amphoraBottles.isEmpty)
            }
        }
        .sheet(isPresented: $addingStore) { AddStoreSheet(model: model) }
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

/// Adding a store client: which one, and which bottle it goes in. A sheet
/// rather than a row in the list, so the list stays a list of what exists.
private struct AddStoreSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var storeID = StoreClient.steam.id
    @State private var bottlePath = ""

    private var bottle: Bottle? { model.amphoraBottles.first { $0.url.path == bottlePath } }
    private var store: StoreClient { StoreClient.named(storeID) ?? .steam }
    private var already: Bool {
        bottle.map { StoreInstaller.installedClient(store, in: $0) != nil } ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a store").font(.title2.bold())

            HStack(spacing: 12) {
                ForEach(StoreClient.all, id: \.id) { candidate in
                    Button { storeID = candidate.id } label: {
                        StoreTile(store: candidate, width: 150)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(storeID == candidate.id ? Color.accentColor : .clear, lineWidth: 3))
                    }
                    .buttonStyle(.plain)
                }
            }

            Picker("Bottle", selection: $bottlePath) {
                ForEach(model.amphoraBottles, id: \.url) { candidate in
                    Text(verbatim: candidate.name).tag(candidate.url.path)
                }
            }
            if already {
                Label("This bottle already has it", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Amphora downloads the store's own installer, runs it in the bottle, and applies the fixes its launcher needs on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") {
                    if let bottle { model.installStore(store, into: bottle) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(already || bottle == nil)
            }
        }
        .padding(20)
        .frame(width: 430)
        .onAppear { if bottle == nil { bottlePath = model.amphoraBottles.first?.url.path ?? "" } }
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
