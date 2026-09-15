import AmphoraKit
import SwiftUI

struct RosettaBanner: View {
    let model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Rosetta 2 is not installed").font(.headline)
                Text("Every Wine engine is Intel code, so no Windows game or store runs without Rosetta 2, and macOS updates can remove it. Amphora installs it through Apple's Software Update, which accepts Apple's Rosetta license.")
                    .font(.caption).foregroundStyle(.secondary)
                if let failure = model.activity.last(where: { $0.text.hasPrefix("✗ Install Rosetta 2") }) {
                    Text(failure.text).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            Spacer()
            Button("Install Rosetta 2") { model.installRosetta() }
                .disabled(model.busyTask != nil)
        }
        .padding(12)
        .background(.orange.opacity(0.12))
    }
}
