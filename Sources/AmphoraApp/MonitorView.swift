import AmphoraKit
import SwiftUI

struct MonitorView: View {
    @Bindable var monitor: MonitorModel

    var body: some View {
        let s = monitor.latest
        Form {
            Section {
                HStack(spacing: 12) {
                    MetricCard(title: "CPU", value: Format.percent(s?.cpuUsage), history: monitor.samples.map { $0.cpuUsage ?? 0 })
                    MetricCard(title: "GPU", value: Format.percent(s?.gpuUtilization), history: monitor.samples.map { $0.gpuUtilization ?? 0 })
                }
                HStack(spacing: 12) {
                    MetricCard(title: "Memory", value: "\(Format.gigabytes(s?.memoryUsedBytes)) / \(Format.gigabytes(s?.memoryTotalBytes)) GB",
                          history: monitor.samples.map { s in s.memoryUsedBytes.map { Double($0) / Double(max(s.memoryTotalBytes, 1)) } ?? 0 })
                    MetricCard(title: "SoC temperature", value: Format.celsius(s?.socTemperature),
                          history: monitor.samples.map { min(($0.socTemperature ?? 0) / 110, 1) })
                }
                LabeledContent("Thermal state", value: s?.thermalStateName ?? "—")
                LabeledContent("GPU memory in use", value: "\(Format.gigabytes(s?.gpuMemoryInUseBytes)) GB")
            }

            Section {
                Toggle("Show on screen", isOn: $monitor.overlayVisible)
                Text("A small click-through panel stays above every window, including full-screen games. It is a separate window: nothing is injected into the game.")
                    .font(.callout).foregroundStyle(.secondary)
            } header: {
                Text("Overlay")
            }

            Section {
                Text("Frame rate cannot be read from outside a game without hooking it. For DXVK games such as The Witcher 3, open Steam from Amphora with the DXVK frame-rate counter on (Stores screen) and it is drawn inside the game.")
                    .font(.callout).foregroundStyle(.secondary)
            } header: {
                Text("FPS")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Live Monitor")
        .onAppear { monitor.begin() }
        .onDisappear { monitor.end() }
    }
}

private struct MetricCard: View {
    let title: LocalizedStringKey
    let value: String
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit().weight(.semibold))
            Sparkline(values: history).frame(height: 28)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            Path { path in
                guard values.count > 1 else { return }
                let step = geo.size.width / CGFloat(values.count - 1)
                for (i, v) in values.enumerated() {
                    let point = CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(min(max(v, 0), 1))))
                    i == 0 ? path.move(to: point) : path.addLine(to: point)
                }
            }
            .stroke(.tint, lineWidth: 1.5)
        }
    }
}
