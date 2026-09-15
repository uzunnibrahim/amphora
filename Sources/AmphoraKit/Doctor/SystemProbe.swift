import Foundation

public struct SystemInfo: Sendable {
    public let macOSVersion: String
    public let model: String?
    public let cpuBrand: String?
    /// Profile chip slug, e.g. `m4-pro`.
    public let chip: String?
    public let memoryGiB: Int
    public let isAppleSilicon: Bool
    /// True when this binary itself runs under Rosetta, which would make every
    /// other reading here describe the translated environment.
    public let runningTranslated: Bool
    public let rosettaInstalled: Bool
    public let rosettaDaemonRunning: Bool
    public let freeDiskBytes: Int64?

    public static func probe() -> SystemInfo {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let brand = sysctlString("machdep.cpu.brand_string")
        let freeBytes = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity

        return SystemInfo(
            macOSVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            model: sysctlString("hw.model"),
            cpuBrand: brand,
            chip: brand.flatMap(chipSlug),
            memoryGiB: Int(ProcessInfo.processInfo.physicalMemory >> 30),
            isAppleSilicon: sysctlInt("hw.optional.arm64") == 1,
            runningTranslated: sysctlInt("sysctl.proc_translated") == 1,
            // Both locations verified on the development machine.
            rosettaInstalled: FileManager.default.fileExists(atPath: "/Library/Apple/usr/share/rosetta") || Rosetta.canRunIntelCode(),
            rosettaDaemonRunning: Shell.run("/usr/bin/pgrep", ["-x", "oahd"], timeout: 5)?.status == 0,
            freeDiskBytes: freeBytes.map(Int64.init)
        )
    }

    /// `Apple M4 Pro` -> `m4-pro`, the form `profiles[].chip` uses.
    public static func chipSlug(_ brand: String) -> String? {
        let regex = try! NSRegularExpression(pattern: #"^Apple (M\d+)(?: (Pro|Max|Ultra))?$"#)
        let range = NSRange(brand.startIndex..., in: brand)
        guard let m = regex.firstMatch(in: brand, range: range), let base = Range(m.range(at: 1), in: brand) else {
            return nil
        }
        var slug = brand[base].lowercased()
        if let tier = Range(m.range(at: 2), in: brand) { slug += "-" + brand[tier].lowercased() }
        return slug
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
