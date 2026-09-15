import AmphoraKit
import AppKit
import SwiftUI

struct RosettaBanner: View {
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Rosetta 2 is not installed").font(.headline)
                Text("Every Wine engine is Intel code, so no Windows game or store can run. macOS updates can remove it. Install it with this command in Terminal:")
                    .font(.caption).foregroundStyle(.secondary)
                Text(Rosetta.installCommand).font(.caption.monospaced()).textSelection(.enabled)
            }
            Spacer()
            Button("Copy command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Rosetta.installCommand, forType: .string)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.12))
    }
}
