import Foundation
import Testing
@testable import AmphoraKit

@Suite("System monitor")
struct SystemMonitorTests {
    @Test func cpuUsageIsTheBusyShareOfTickDeltas() {
        // One core: +30 user, +10 system, +60 idle, +0 nice -> 40 % busy.
        #expect(SystemMonitor.cpuUsage(previous: [100, 50, 1000, 0], current: [130, 60, 1060, 0]) == 0.4)
        #expect(SystemMonitor.cpuUsage(previous: [1, 1, 1, 1], current: [1, 1, 1, 1]) == nil, "no ticks elapsed")
        #expect(SystemMonitor.cpuUsage(previous: [1, 2, 3, 4], current: [1, 2, 3]) == nil)
    }

    @Test func cpuTickCountersWrapAround() {
        // user wraps from 2^32 - 10 to 10: a delta of 20.
        let usage = SystemMonitor.cpuUsage(previous: [UInt32.max - 9, 0, 0, 0], current: [10, 0, 80, 0])
        #expect(usage == 0.2)
    }

    /// Readings shaped like the ones taken on the M4 Pro: plausible PMU tdie
    /// values next to PMU tdev sensors reporting about -9200 °C.
    @Test func socTemperatureIgnoresImpossibleSensors() {
        let readings: [(name: String, celsius: Double)] = [
            ("PMU tdev1", -9201.1), ("PMU tdie1", 44.2), ("PMU tdie3", 46.1),
            ("NAND CH0 temp", 38.0), ("PMU tcal", 51.8),
        ]
        #expect(SystemMonitor.socTemperature(readings) == 46.1)
        #expect(SystemMonitor.socTemperature([("PMU tdev1", -9201.1), ("PMU tcal", 51.8)]) == 51.8)
        #expect(SystemMonitor.socTemperature([("PMU tdev1", -9201.1)]) == nil)
    }

    @Test func parsesGPUPerformanceStatistics() {
        let parsed = SystemMonitor.parseGPU(["Device Utilization %": NSNumber(value: 21), "In use system memory": NSNumber(value: 1_195_769_856)])
        #expect(parsed.utilization == 0.21)
        #expect(parsed.memoryInUse == 1_195_769_856)
        #expect(SystemMonitor.parseGPU([:]).utilization == nil)
    }

    @Test func liveSampleReportsMemoryAndPrimesCPU() {
        let monitor = SystemMonitor()
        let first = monitor.sample()
        #expect(first.memoryTotalBytes > 0)
        #expect(first.cpuUsage == nil, "CPU usage needs two readings")
        #expect((0...3).contains(first.thermalState))
    }
}
