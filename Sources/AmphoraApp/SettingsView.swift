import AmphoraKit
import AppKit
import SwiftUI

/// Everything that is a choice rather than a thing to do, in one place, so the
/// screens someone uses to play a game hold only what playing a game needs.
struct SettingsView: View {
    let model: AppModel
    @AppStorage("steamFPSCounter") private var fpsCounter = false

    var body: some View {
        Form {
            Section {
                if model.problems.isEmpty {
                    Label("Nothing is in the way", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    ForEach(Array(model.problems.enumerated()), id: \.offset) { _, check in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(check.title, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                            Text(verbatim: check.detail).font(.caption).foregroundStyle(.secondary)
                            if let fix = check.fix {
                                Text(verbatim: fix).font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if let when = model.lastRefresh {
                    LabeledContent("Last checked", value: when.formatted(date: .omitted, time: .shortened))
                }
            } header: {
                Text("This Mac")
            }

            Section {
                Toggle("Frame-rate counter in DXVK games", isOn: $fpsCounter)
                Text("Starts Steam with DXVK's own counter, which games like The Witcher 3 then draw in their corner. It only takes effect when Steam is not already running.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("While playing")
            }

            Section {
                Toggle("Show engines, bottles, live readings and accounts",
                       isOn: Bindable(model).showAdvancedScreens)
                Text("Adds the screens for building and inspecting bottles. Nothing needs them to install a game and play it.")
                    .font(.caption).foregroundStyle(.secondary)

                Toggle("Offer test versions of engines", isOn: Bindable(model).showBetaEngines)
                Text("Betas, builds carrying an experimental graphics layer, and Wine's own staging and development branches. Off, Amphora lists and installs finished releases only.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("What to show")
            }

            Section {
                LabeledContent("Version", value: AmphoraVersion.current)
                LabeledContent("Engines and bottles") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AmphoraPaths.support])
                    }
                }
                Text("Amphora keeps everything it installs under its own folder and never writes into a CrossOver bottle. Apple's D3DMetal, which Direct3D 12 games need, is the one thing its licence does not let Amphora ship: you install Game Porting Toolkit yourself.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("About")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}

/// The one thing that stops everything, at the top of whatever screen is open.
/// Rosetta has a button because Amphora can install it; the rest name their own
/// fix, because they are not Amphora's to carry out.
struct ProblemBanner: View {
    let model: AppModel

    var body: some View {
        if let problem = model.problems.first {
            let rosetta = problem.title == "Rosetta 2"
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: rosetta ? String(localized: "Rosetta 2 is not installed") : problem.title)
                        .font(.headline)
                    Text(verbatim: rosetta
                         ? String(localized: "Every Wine engine is Intel code, so no Windows game or store runs without Rosetta 2, and macOS updates can remove it. Amphora installs it through Apple's Software Update, which accepts Apple's Rosetta license.")
                         : problem.detail)
                        .font(.caption).foregroundStyle(.secondary)
                    if !rosetta, let fix = problem.fix {
                        Text(verbatim: fix).font(.caption).foregroundStyle(.orange)
                    }
                    if rosetta, let failure = model.activity.last(where: { $0.text.hasPrefix("✗ Install Rosetta 2") }) {
                        Text(verbatim: failure.text).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                Spacer()
                if rosetta {
                    Button("Install Rosetta 2") { model.installRosetta() }
                        .disabled(model.busyTask != nil)
                }
            }
            .padding(12)
            .background(.orange.opacity(0.12))
        }
    }
}
