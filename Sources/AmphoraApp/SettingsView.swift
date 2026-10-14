import AmphoraKit
import AppKit
import SwiftUI

/// The handful of things that are genuinely a preference. Everything Amphora
/// needs in order to run a game it decides for itself, so none of that is here.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettings(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            AboutSettings(model: model)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 460)
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage("steamFPSCounter") private var fpsCounter = false

    var body: some View {
        Form {
            Section {
                Toggle("Show the frame rate while playing", isOn: $fpsCounter)
                Text("Draws a small counter in the corner of the game. It takes effect the next time the game's store is started.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Games and settings") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AmphoraPaths.support])
                    }
                }
                Text("Everything Amphora installs stays in this one folder. Deleting it removes the games it downloaded too.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}

private struct AboutSettings: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            if let icon = NSImage(named: NSImage.applicationIconName) {
                Image(nsImage: icon).resizable().frame(width: 84, height: 84)
            }
            Text(verbatim: "Amphora").font(.title2.weight(.semibold))
            Text(verbatim: AmphoraVersion.current).font(.callout).foregroundStyle(.secondary)
            Text("Amphora runs Windows games on Apple Silicon Macs. It installs what each game needs on its own, and never asks you to set anything up in a terminal.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Text("Direct3D 12 games also need Apple's Game Porting Toolkit, which Apple does not allow Amphora to include.")
                .font(.caption).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Text(verbatim: "© 2026 İbrahim Uzun")
                .font(.caption).foregroundStyle(.tertiary)
            // Present only in a bundle built by build-app.sh.
            if let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") {
                Button("Third-party licenses") { NSWorkspace.shared.open(notices) }
                    .buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
