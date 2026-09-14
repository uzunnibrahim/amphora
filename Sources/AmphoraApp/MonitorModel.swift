import AmphoraKit
import AppKit
import Observation
import SwiftUI

/// Samples the machine every two seconds while the monitor or the overlay is
/// visible. Reads the machine, never a game process.
@MainActor
@Observable
final class MonitorModel {
    private let monitor = SystemMonitor()
    private var timer: Timer?
    private var viewers = 0

    private(set) var samples: [SystemSample] = []
    var latest: SystemSample? { samples.last }

    var overlayVisible = false {
        didSet {
            guard overlayVisible != oldValue else { return }
            if overlayVisible {
                begin()
                OverlayController.shared.show(model: self)
            } else {
                OverlayController.shared.hide()
                end()
            }
        }
    }

    func begin() {
        viewers += 1
        guard timer == nil else { return }
        let monitor = self.monitor
        Task.detached { _ = monitor.sample() }  // primes CPU tick deltas
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    func end() {
        viewers = max(viewers - 1, 0)
        if viewers == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() async {
        let monitor = self.monitor
        let sample = await Task.detached { monitor.sample() }.value
        samples.append(sample)
        if samples.count > 90 { samples.removeFirst(samples.count - 90) }
    }
}

/// A borderless, click-through panel above everything, including full-screen
/// Spaces. It is a separate window drawn by the window server; nothing is
/// injected into the game.
@MainActor
final class OverlayController {
    static let shared = OverlayController()
    private var panel: NSPanel?

    func show(model: MonitorModel) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 84),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.ignoresMouseEvents = true
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.contentView = NSHostingView(rootView: OverlayHUD(model: model))
            self.panel = panel
        }
        if let frame = NSScreen.main?.visibleFrame, let panel {
            panel.setFrameOrigin(NSPoint(x: frame.minX + 16, y: frame.maxY - panel.frame.height - 16))
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

struct OverlayHUD: View {
    let model: MonitorModel

    var body: some View {
        let s = model.latest
        VStack(alignment: .leading, spacing: 3) {
            Text("CPU \(Format.percent(s?.cpuUsage))   GPU \(Format.percent(s?.gpuUtilization))")
            Text("RAM \(Format.gigabytes(s?.memoryUsedBytes))/\(Format.gigabytes(s?.memoryTotalBytes)) GB")
            Text("SoC \(Format.celsius(s?.socTemperature))   \(s?.thermalStateName ?? "—")")
        }
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }
}

enum Format {
    static func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0 * 100) } ?? "—" }
    static func gigabytes(_ bytes: Int64?) -> String { bytes.map { String(format: "%.1f", Double($0) / 1_073_741_824) } ?? "—" }
    static func celsius(_ value: Double?) -> String { value.map { String(format: "%.0f °C", $0) } ?? "—" }
}
