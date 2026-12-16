import AmphoraKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where games come from. Two stores as tiles you could pick out across the
/// room, and the setup file somebody downloaded themselves. Adding a store is
/// one button: whatever Amphora needs underneath it installs on its own.
struct StoreView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(title: "Stores",
                           subtitle: "Sign in and install your games there. Amphora sets up everything they need to run on this Mac.") {
                    Image(systemName: "bag.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(Palette.moon.opacity(0.22))
                }

                VStack(alignment: .leading, spacing: 26) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 268, maximum: 320), spacing: 22)],
                              alignment: .leading, spacing: 22) {
                        ForEach(StoreClient.all, id: \.id) { store in
                            StoreCard(model: model, store: store)
                        }
                    }

                    DownloadedProgram(model: model)
                }
                .padding(28)
            }
        }
        .background(Palette.backdrop)
        .navigationTitle("Stores")
    }
}

/// A store, as a tile with its own weather: a coloured field, a big soft glyph,
/// the name written into the art, and one button that says the only two things
/// it can say.
private struct StoreCard: View {
    let model: AppModel
    let store: StoreClient
    @State private var hovering = false

    private var place: Bottle? { model.bottle(for: store) }
    private var installed: Bool { place != nil }

    private var signedIn: Bool {
        guard let place else { return false }
        return model.accounts.contains { status in
            guard status.store == store.id, status.bottleName == place.name else { return false }
            if case .signedIn = status.state { return true }
            return false
        }
    }

    private var glyph: String { Palette.storeGlyph(store.id) }
    private var glow: Color { Palette.storeGlow(store.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: Palette.storeColours(store.id),
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [glow.opacity(hovering ? 0.55 : 0.32), .clear],
                               center: .init(x: 0.8, y: 0.2), startRadius: 4, endRadius: 190)
                Image(systemName: glyph)
                    .font(.system(size: 108, weight: .light))
                    .foregroundStyle(.white.opacity(0.10))
                    .offset(x: 88, y: 34)
                VStack(alignment: .leading, spacing: 7) {
                    Image(systemName: glyph)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                    Text(verbatim: store.displayName)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .frame(height: 158)
            .clipped()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    StatusPill(text: pill.text, tint: pill.tint, filled: pill.filled)
                    Spacer(minLength: 0)
                }
                Text(verbatim: blurb)
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    model.addStore(store)
                } label: {
                    Label(installed ? "Open" : "Add", systemImage: installed ? "arrow.up.forward" : "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(installed ? glow : Palette.ember)
                .controlSize(.large)
                .disabled(model.busyTask != nil)
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(hovering ? glow.opacity(0.55) : Color(nsColor: .separatorColor)))
        .shadow(color: glow.opacity(hovering ? 0.32 : 0), radius: hovering ? 20 : 0, y: 8)
        .shadow(color: .black.opacity(0.16), radius: hovering ? 12 : 6, y: hovering ? 6 : 3)
        .scaleEffect(hovering ? 1.015 : 1)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.2), value: hovering)
    }

    /// Amphora reads who is signed in, and which games are installed, from
    /// Steam's and Epic's own files. It has no such reading for the others, so
    /// their card must not claim a sign-in is missing or promise a shelf.
    private var tracked: Bool { [StoreClient.steam.id, StoreClient.epic.id].contains(store.id) }

    private var pill: (text: String, tint: Color, filled: Bool) {
        if !installed { return (String(localized: "Not added yet"), .secondary, false) }
        if !tracked { return (String(localized: "Added"), .green, true) }
        if signedIn { return (String(localized: "Signed in"), .green, true) }
        return (String(localized: "Sign in needed"), Palette.ember, true)
    }

    private var blurb: String {
        if !installed {
            return String(localized: "Amphora installs it and everything it needs, then opens it.")
        }
        if !tracked {
            return String(localized: "Open it to sign in, install a game or play one. Its games are started from its own window.")
        }
        return signedIn
            ? String(localized: "Open it to install a game or to check for updates.")
            : String(localized: "Open it and sign in; your games appear under My Games.")
    }
}

/// The other way a game gets here: a setup file from somewhere else.
private struct DownloadedProgram: View {
    let model: AppModel
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                LinearGradient(colors: [Palette.moss, Palette.pineDeep],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Palette.emberWarm)
            }
            .frame(width: 62, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("Something you downloaded").font(.headline)
                Text("A game or a program that did not come from a store. Its own installer opens and you answer it as usual.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: 460, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        if let file = Self.pick(message: String(localized: "Choose the installer you downloaded"),
                                                extensions: WindowsProgram.runnableExtensions,
                                                startingAt: Self.downloads) {
                            model.installDownloaded(file)
                        }
                    } label: {
                        Label("Choose an installer…", systemImage: "square.and.arrow.down")
                    }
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
                    }
                }
                .disabled(model.busyTask != nil)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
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
