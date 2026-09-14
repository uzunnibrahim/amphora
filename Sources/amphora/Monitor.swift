import AmphoraKit
import ArgumentParser
import Foundation

struct Monitor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print CPU, GPU, memory and temperature readings.",
        discussion: """
        Reads the machine, never the game: nothing is injected into any process, and \
        no root is needed. Frame rate is not here because it cannot be read from \
        outside a game without hooking it; use `amphora launch --hud` for Apple's \
        Metal Performance HUD.
        """
    )

    @Option(help: "Number of readings.")
    var count = 5

    @Option(help: "Seconds between readings.")
    var interval = 1.0

    func run() throws {
        let monitor = SystemMonitor()
        _ = monitor.sample() // primes CPU tick deltas
        for i in 0..<max(count, 1) {
            Thread.sleep(forTimeInterval: max(interval, 0.2))
            print(Self.line(monitor.sample()))
            if i == count - 1 { break }
        }
    }

    static func line(_ s: SystemSample) -> String {
        func percent(_ v: Double?) -> String { v.map { String(format: "%3.0f%%", $0 * 100) } ?? "  —" }
        func gb(_ v: Int64?) -> String { v.map { String(format: "%.1f", Double($0) / 1_073_741_824) } ?? "—" }
        let temp = s.socTemperature.map { String(format: "%.0f °C", $0) } ?? "—"
        return "CPU \(percent(s.cpuUsage))  GPU \(percent(s.gpuUtilization)) (\(gb(s.gpuMemoryInUseBytes)) GB)  RAM \(gb(s.memoryUsedBytes))/\(gb(s.memoryTotalBytes)) GB  SoC \(temp)  thermal \(s.thermalStateName)"
    }
}
