import AmphoraKit
import SwiftUI

enum Section_: String, CaseIterable, Identifiable, Hashable {
    case library, stores

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .library: "My Games"
        case .stores: "Stores"
        }
    }

    var icon: String {
        switch self {
        case .library: "square.grid.2x2"
        case .stores: "bag"
        }
    }
}

struct ContentView: View {
    let model: AppModel
    @State private var selection: Section_ = .library

    var body: some View {
        NavigationSplitView {
            List(Section_.allCases, selection: Binding(
                get: { Optional(selection) },
                set: { if let new = $0 { selection = new } }
            )) { item in
                Label(item.title, systemImage: item.icon).tag(item)
                    .padding(.vertical, 2)
            }
            .navigationSplitViewColumnWidth(min: 176, ideal: 188, max: 220)
        } detail: {
            Group {
                switch selection {
                case .library: LibraryView(model: model)
                case .stores: StoreView(model: model)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { ProblemBanner(model: model) }
            .toolbar {
                ToolbarItem(placement: .status) { BusyIndicator(model: model) }
            }
        }
        .tint(Palette.ember)
        .task { await model.refresh() }
        // A store downloads a game, or a game is quit, while Amphora sits in
        // the background. Coming back to it is when that has to show.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .alert(item: Binding(get: { model.lastFailure }, set: { model.lastFailure = $0 })) { failure in
            Alert(title: Text(verbatim: failure.title),
                  message: Text(verbatim: Self.readable(failure.detail)),
                  dismissButton: .default(Text("OK")))
        }
    }

    /// The machinery's own words, trimmed to the one line a person can act on.
    /// The whole thing is still in the log for whoever wants it.
    static func readable(_ detail: String) -> String {
        let cleaned = detail
            .replacingOccurrences(of: "description: ", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var first = cleaned.split(whereSeparator: \.isNewline).first.map(String.init) ?? cleaned
        // AmphoraKit's messages end with what to type in a terminal, which is
        // the command line's way of helping. Nobody using this window is asked
        // to type anything, so the sentence stops before it.
        for advice in ["; run `", "; create the bottle with", "; pass --", ": `amphora "] {
            if let cut = first.range(of: advice) { first = String(first[..<cut.lowerBound]) }
        }
        return first.count > 240 ? String(first.prefix(240)) + "…" : first
    }
}

/// What Amphora is doing right now, in the one place a Mac app puts it. Nothing
/// is shown when nothing is happening.
private struct BusyIndicator: View {
    let model: AppModel

    var body: some View {
        if let busy = model.busyTask {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(verbatim: busy).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 4)
            .transition(.opacity)
        }
    }
}

/// The one thing that stops everything, above whatever is open. Rosetta is the
/// only one Amphora can put right itself, so it is the only one with a button.
struct ProblemBanner: View {
    let model: AppModel

    var body: some View {
        if let problem = model.problems.first {
            let rosetta = problem.title == "Rosetta 2"
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rosetta ? "One more piece is needed" : "Something is in the way")
                        .font(.callout.weight(.semibold))
                    Text(verbatim: rosetta
                         ? String(localized: "Windows games are built for Intel chips. Amphora can install Apple's translator for you; it takes a minute.")
                         : problem.detail)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if rosetta {
                    Button("Install") { model.installRosetta() }
                        .disabled(model.busyTask != nil)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(.orange.opacity(0.13))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}
