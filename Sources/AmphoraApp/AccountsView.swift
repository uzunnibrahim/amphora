import AmphoraKit
import SwiftUI

struct AccountsView: View {
    let model: AppModel

    var body: some View {
        Form {
            Section {
                Text("Amphora never asks for or stores your passwords. You sign in inside each store's own window; this screen only reads whether a client remembers a sign-in. Account names, IDs and sign-in tokens are never read or shown.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section {
                if model.accounts.isEmpty {
                    Text("No store clients installed yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(model.accounts.enumerated()), id: \.offset) { _, account in
                    LabeledContent {
                        switch account.state {
                        case .clientNotInstalled:
                            Text("Not installed").foregroundStyle(.secondary)
                        case .notSignedIn:
                            StatusLabel(ok: false, text: "Not signed in")
                        case .signedIn(let name, let remembered):
                            VStack(alignment: .trailing) {
                                if let name {
                                    StatusLabel(ok: true, text: "Signed in as \(name)")
                                } else {
                                    StatusLabel(ok: true, text: "Signed in")
                                }
                                if remembered {
                                    Text("Remembered by the client").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } label: {
                        Text(account.store == "steam" ? "Steam" : "Epic Games")
                        Text(account.bottleName).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Store sign-ins")
            }

            Section {
                Text("Linking your Steam library with a Steam Web API key, kept in the macOS Keychain, is planned.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Epic has no official library API, so only whether the launcher remembers a sign-in can be shown.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Libraries")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Accounts")
    }
}
