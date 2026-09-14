@preconcurrency import Darwin
import Foundation
@preconcurrency import IOKit

/// One reading of the machine while a game runs. Every value is optional
/// except total memory: a source that cannot be read is shown as missing, not
/// as zero.
public struct SystemSample: Sendable, Equatable {
    public let date: Date
    /// 0...1 across all cores, since the previous sample.
    public let cpuUsage: Double?
    /// 0...1, the GPU's `Device Utilization %`.
    public let gpuUtilization: Double?
    public let gpuMemoryInUseBytes: Int64?
    public let memoryUsedBytes: Int64?
    public let memoryTotalBytes: Int64
    /// Hottest plausible SoC die sensor, °C.
    public let socTemperature: Double?
    /// ProcessInfo.ThermalState raw value: 0 nominal, 1 fair, 2 serious, 3 critical.
    public let thermalState: Int

    public var thermalStateName: String {
        ["nominal", "fair", "serious", "critical"].indices.contains(thermalState)
            ? ["nominal", "fair", "serious", "critical"][thermalState] : "unknown"
    }
}

/// Samples CPU, GPU, memory and temperature without touching any game process
/// and without root. Sources verified on an M4 Pro, macOS 26.6.2:
/// `host_processor_info`, `host_statistics64`, the IOAccelerator
/// `PerformanceStatistics` registry property, and the IOHID event system's
/// temperature services (a private API, resolved at runtime and optional).
public final class SystemMonitor: @unchecked Sendable {
    private var previousTicks: [UInt32]?
    private let temperature = TemperatureSensors()
    private let lock = NSLock()

    public init() {}

    public func sample() -> SystemSample {
        lock.lock()
        defer { lock.unlock() }
        let ticks = Self.cpuTicks()
        var cpu: Double?
        if let previous = previousTicks, let ticks {
            cpu = Self.cpuUsage(previous: previous, current: ticks)
        }
        previousTicks = ticks
        let gpu = Self.gpuStatistics()
        return SystemSample(
            date: Date(),
            cpuUsage: cpu,
            gpuUtilization: gpu.utilization,
            gpuMemoryInUseBytes: gpu.memoryInUse,
            memoryUsedBytes: Self.memoryUsedBytes(),
            memoryTotalBytes: Int64(ProcessInfo.processInfo.physicalMemory),
            socTemperature: temperature.readings().flatMap(Self.socTemperature),
            thermalState: ProcessInfo.processInfo.thermalState.rawValue
        )
    }

    // MARK: - CPU

    /// Per core: user, system, idle, nice.
    static func cpuTicks() -> [UInt32]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var ticks: [UInt32] = []
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            for state in [CPU_STATE_USER, CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE] {
                ticks.append(UInt32(bitPattern: info[base + Int(state)]))
            }
        }
        return ticks
    }

    /// Busy share of all ticks between two readings. Counters are 32-bit and
    /// wrap, so deltas are taken modulo 2³².
    static func cpuUsage(previous: [UInt32], current: [UInt32]) -> Double? {
        guard previous.count == current.count, !current.isEmpty, current.count % 4 == 0 else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for i in stride(from: 0, to: current.count, by: 4) {
            let user = UInt64(current[i] &- previous[i])
            let system = UInt64(current[i + 1] &- previous[i + 1])
            let idle = UInt64(current[i + 2] &- previous[i + 2])
            let nice = UInt64(current[i + 3] &- previous[i + 3])
            busy += user + system + nice
            total += user + system + idle + nice
        }
        return total == 0 ? nil : Double(busy) / Double(total)
    }

    // MARK: - Memory

    /// Active + wired + compressed pages, close to Activity Monitor's "Memory Used".
    static func memoryUsedBytes() -> Int64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = Int64(stats.active_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return pages * Int64(getpagesize())
    }

    // MARK: - GPU

    static func gpuStatistics() -> (utilization: Double?, memoryInUse: Int64?) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            let property = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            IOObjectRelease(entry)
            if let stats = property?.takeRetainedValue() as? [String: Any] {
                return parseGPU(stats)
            }
        }
        return (nil, nil)
    }

    /// Key names read from `ioreg -c IOAccelerator` on AGXAcceleratorG16X.
    static func parseGPU(_ stats: [String: Any]) -> (utilization: Double?, memoryInUse: Int64?) {
        let utilization = (stats["Device Utilization %"] as? NSNumber).map { min(max($0.doubleValue / 100, 0), 1) }
        let memory = (stats["In use system memory"] as? NSNumber)?.int64Value
        return (utilization, memory)
    }

    // MARK: - Temperature

    /// Die sensors are named `PMU tdie*` on the machine this was verified on;
    /// `PMU tdev*` report nonsense (about −9200 °C), so anything outside a
    /// physical range is discarded before choosing.
    static func socTemperature(_ readings: [(name: String, celsius: Double)]) -> Double? {
        let plausible = readings.filter { $0.celsius > 0 && $0.celsius < 130 }
        let dies = plausible.filter { $0.name.lowercased().contains("tdie") }
        return (dies.isEmpty ? plausible.filter { $0.name.hasPrefix("PMU") } : dies).map(\.celsius).max()
    }
}

/// The IOHID event system's temperature services. Private API: every symbol is
/// looked up at runtime, and if any is missing temperatures are simply absent.
private final class TemperatureSensors: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private let services: [AnyObject]
    private let copyProperty: CopyPropertyFn?
    private let copyEvent: CopyEventFn?
    private let getFloat: GetFloatFn?
    private let client: AnyObject?

    init() {
        let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(iokit, name).map { unsafeBitCast($0, to: type) }
        }
        copyProperty = sym("IOHIDServiceClientCopyProperty", CopyPropertyFn.self)
        copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEventFn.self)
        getFloat = sym("IOHIDEventGetFloatValue", GetFloatFn.self)
        guard let create = sym("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else {
            self.client = nil
            services = []
            return
        }
        // Apple Silicon temperature sensors: vendor usage page 0xff00, usage 5.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        self.client = client
        services = (copyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []
    }

    func readings() -> [(name: String, celsius: Double)]? {
        guard client != nil, let copyProperty, let copyEvent, let getFloat, !services.isEmpty else { return nil }
        let temperatureEvent: Int64 = 15
        let levelField: Int32 = 15 << 16
        return services.compactMap { service in
            guard let event = copyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            return (name, getFloat(event, levelField))
        }
    }
}
