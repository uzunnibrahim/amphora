import AmphoraKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where games come from. Two stores, and the setup file somebody downloaded
/// themselves. Adding a store is one button: whatever Amphora needs underneath
/// it installs on its own.
struct StoreView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Stores").font(.title.weight(.bold))
                    Text("Sign in to a store and install your games there. Amphora sets up everything they need to run on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: 520, alignment: .leading)
                }

                HStack(spacing: 20) {
                    ForEach(StoreClient.all, id: \.id) { store in
                        StoreCard(model: model, store: store)
                    }
                }

                Divider().padding(.vertical, 4)

                DownloadedProgram(model: model)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(
            LinearGradient(colors: [Color(nsColor: .windowBackgroundColor),
                                    Color(nsColor: .underPageBackgroundColor)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .navigationTitle("Stores")
    }
}

/// A store, as a tile with its own colours. The mark is drawn rather than taken
/// from the client: a store's logo is its own.
private struct StoreCard: View {
    let model: AppModel
    let store: StoreClient
    @State private var hovering = false

    private var place: Bottle? { model.bottle(for: store) }
    private var installed: Bool { place != nil }

    private var signedIn: Bool {
        guard let place else { return false }
        return model.accounts.contains { status in
            status.store == store.id && status.bottleName == place.name && {
                if case .signedIn = status.state { return true }
                return false
            }()
        }
    }

    private var colours: [Color] {
        store.id == "steam"
            ? [Color(red: 0.11, green: 0.16, blue: 0.24), Color(red: 0.04, green: 0.07, blue: 0.11)]
            : [Color(red: 0.17, green: 0.17, blue: 0.19), Color(red: 0.04, green: 0.04, blue: 0.05)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: store.id == "steam" ? "gamecontroller.fill" : "bag.fill")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(height: 128)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: store.displayName).font(.headline)
                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    model.addStore(store)
                } label: {
                    Label(installed ? "Open" : "Add", systemImage: installed ? "arrow.up.forward" : "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.busyTask != nil)
            }
            .padding(14)
        }
        .frame(width: 260)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(hovering ? 0.18 : 0.08), radius: hovering ? 12 : 5, y: hovering ? 5 : 2)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: hovering)
    }

    private var status: String {
        guard installed else { return String(localized: "Not added yet") }
        return signedIn ? String(localized: "Signed in") : String(localized: "Added — sign in to see your games")
    }
}

/// The other way a game gets here: a setup file from somewhere else.
private struct DownloadedProgram: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Something you downloaded").font(.title3.weight(.semibold))
            Text("A game or a program that did not come from a store. Its own installer opens and you answer it as usual.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: 520, alignment: .leading)
            HStack(spacing: 10) {
                Button {
                    if let file = Self.pick(message: String(localized: "Choose the installer you downloaded"),
                                            extensions: WindowsProgram.runnableExtensions,
                                            startingAt: Self.downloads) {
                        model.installDownloaded(file)
                    }
                } label: {
                    Label("Choose an installer…", systemImage: "shippingbox")
                }
                .controlSize(.large)

                if let place = model.placeForDownloads {
                    Button {
                        if let file = Self.pick(message: String(localized: "Choose a program to start"),
                                                extensions: ["exe"],
                                                startingAt: place.url.appendingPathComponent("drive_c")) {
                            model.startDownloaded(file, in: place)
                        }
                    } label: {
                        Label("Start one you installed…", systemImage: "play")
                    }
                    .controlSize(.large)
                }
            }
            .disabled(model.busyTask != nil)
        }
    }

    static var downloads: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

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
