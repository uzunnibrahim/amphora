import AmphoraKit
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case games, stores, settings, checks, engines, monitor, accounts

    var id: String { rawValue }

    /// What someone who wants to play a game needs, and nothing else. The rest
    /// is for building and inspecting bottles, and appears when asked for.
    static let everyday: [SidebarItem] = [.games, .stores, .settings]
    static let advanced: [SidebarItem] = [.checks, .engines, .monitor, .accounts]

    var title: LocalizedStringKey {
        switch self {
        case .games: "Games"
        case .stores: "Stores"
        case .settings: "Settings"
        case .checks: "Checks"
        case .engines: "Engines & Bottles"
        case .monitor: "Live Monitor"
        case .accounts: "Accounts"
        }
    }

    var icon: String {
        switch self {
        case .games: "gamecontroller"
        case .stores: "bag"
        case .settings: "gearshape"
        case .checks: "gauge.with.dots.needle.33percent"
        case .engines: "shippingbox"
        case .monitor: "waveform.path.ecg"
        case .accounts: "person.crop.circle"
        }
    }
}

struct ContentView: View {
    let model: AppModel
    let monitor: MonitorModel
    @State private var selection: SidebarItem? = .games

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarItem.everyday) { item in
                    Label(item.title, systemImage: item.icon).tag(item)
                }
                if model.showAdvancedScreens {
                    Section("Advanced") {
                        ForEach(SidebarItem.advanced) { item in
                            Label(item.title, systemImage: item.icon).tag(item)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch selection ?? .games {
                case .games: GamesView(model: model)
                case .stores: StoresView(model: model)
                case .settings: SettingsView(model: model)
                case .checks: OverviewView(model: model)
                case .engines: EnginesView(model: model)
                case .monitor: MonitorView(monitor: monitor)
                case .accounts: AccountsView(model: model)
                }
            }
            .safeAreaInset(edge: .top) { ProblemBanner(model: model) }
            .toolbar {
                if let busy = model.busyTask {
                    ToolbarItem {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(busy).lineLimit(1).foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing)
                }
            }
        }
        .task { await model.refresh() }
        .onChange(of: model.showAdvancedScreens) { _, shown in
            // A screen that just disappeared cannot stay selected.
            if !shown, let selection, SidebarItem.advanced.contains(selection) { self.selection = .settings }
        }
    }
}
