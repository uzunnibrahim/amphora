import AmphoraKit
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview, games, stores, engines, monitor, accounts

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .overview: "Overview"
        case .games: "Games"
        case .stores: "Stores"
        case .engines: "Engines & Bottles"
        case .monitor: "Live Monitor"
        case .accounts: "Accounts"
        }
    }

    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .games: "gamecontroller"
        case .stores: "bag"
        case .engines: "shippingbox"
        case .monitor: "waveform.path.ecg"
        case .accounts: "person.crop.circle"
        }
    }
}

struct ContentView: View {
    let model: AppModel
    let monitor: MonitorModel
    @State private var selection: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.icon).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch selection ?? .overview {
                case .overview: OverviewView(model: model)
                case .games: GamesView(model: model)
                case .stores: StoresView(model: model)
                case .engines: EnginesView(model: model)
                case .monitor: MonitorView(monitor: monitor)
                case .accounts: AccountsView(model: model)
                }
            }
            .safeAreaInset(edge: .top) {
                if model.system?.rosettaInstalled == false { RosettaBanner(model: model) }
            }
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
    }
}

