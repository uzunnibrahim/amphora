import Foundation

/// The Windows version a prefix reports, written exactly the way winecfg writes
/// it (Wine 11.0, `programs/winecfg/appdefaults.c`).
///
/// Verified on this machine on 2026-09-15: after these writes `cmd /c ver` in a
/// prefix went from "Microsoft Windows 10.0.19045" to "Microsoft Windows
/// 6.1.7601". Every version the recipe schema allows is NT-family, so only that
/// one of winecfg's three branches is reproduced here.
public struct WindowsVersion: Sendable, Equatable {
    public let id: String
    public let name: String
    let currentVersion: String
    let major: UInt32
    let minor: UInt32
    let build: UInt32
    /// Update build revision. Zero means the value is removed rather than written.
    let updateBuildRevision: UInt32
    let servicePack: String
    let servicePackMajor: UInt32
    let servicePackMinor: UInt32

    static let nt = #"HKLM\Software\Microsoft\Windows NT\CurrentVersion"#
    static let nineX = #"HKLM\Software\Microsoft\Windows\CurrentVersion"#
    static let productOptions = #"HKLM\System\CurrentControlSet\Control\ProductOptions"#
    static let control = #"HKLM\System\CurrentControlSet\Control\Windows"#
    static let environment = #"HKLM\System\CurrentControlSet\Control\Session Manager\Environment"#
    static let wine = #"HKCU\Software\Wine"#

    public static let all: [WindowsVersion] = [
        WindowsVersion(id: "win11", name: "Windows 11", currentVersion: "6.3", major: 10, minor: 0,
                       build: 22000, updateBuildRevision: 588, servicePack: "", servicePackMajor: 0, servicePackMinor: 0),
        WindowsVersion(id: "win10", name: "Windows 10", currentVersion: "6.3", major: 10, minor: 0,
                       build: 19045, updateBuildRevision: 5796, servicePack: "", servicePackMajor: 0, servicePackMinor: 0),
        WindowsVersion(id: "win8", name: "Windows 8", currentVersion: "6.2", major: 6, minor: 2,
                       build: 9200, updateBuildRevision: 0, servicePack: "", servicePackMajor: 0, servicePackMinor: 0),
        WindowsVersion(id: "win7", name: "Windows 7", currentVersion: "6.1", major: 6, minor: 1,
                       build: 7601, updateBuildRevision: 0, servicePack: "Service Pack 1", servicePackMajor: 1, servicePackMinor: 0),
        WindowsVersion(id: "winxp", name: "Windows XP", currentVersion: "5.1", major: 5, minor: 1,
                       build: 2600, updateBuildRevision: 0, servicePack: "Service Pack 3", servicePackMajor: 3, servicePackMinor: 0),
    ]

    public static func named(_ id: String) -> WindowsVersion? {
        all.first { $0.id == id }
    }

    /// The values to write, in winecfg's own order.
    public var writes: [(key: String, name: String, type: String, data: String)] {
        var out: [(key: String, name: String, type: String, data: String)] = [
            (Self.nt, "CurrentVersion", "REG_SZ", currentVersion),
        ]
        if updateBuildRevision > 0 {
            out.append((Self.nt, "UBR", "REG_DWORD", String(updateBuildRevision)))
        }
        out += [
            (Self.nt, "CurrentMajorVersionNumber", "REG_DWORD", String(major)),
            (Self.nt, "CurrentMinorVersionNumber", "REG_DWORD", String(minor)),
            (Self.nt, "CSDVersion", "REG_SZ", servicePack),
            (Self.nt, "CurrentBuild", "REG_SZ", String(build)),
            (Self.nt, "CurrentBuildNumber", "REG_SZ", String(build)),
            (Self.nt, "ProductName", "REG_SZ", "Microsoft \(name)"),
            (Self.productOptions, "ProductType", "REG_SZ", "WinNT"),
            // MAKEWORD(service pack minor, service pack major).
            (Self.control, "CSDVersion", "REG_DWORD", String((servicePackMajor << 8) | servicePackMinor)),
            (Self.environment, "OS", "REG_SZ", "Windows_NT"),
        ]
        return out
    }

    /// Values that have to go, or the prefix answers with two versions at once.
    /// The last one is winecfg's own per-application override, which a global
    /// setting clears.
    public var removals: [(key: String, name: String)] {
        var out: [(key: String, name: String)] = [
            (Self.nineX, "VersionNumber"), (Self.nineX, "SubVersionNumber"), (Self.nineX, "ProductName"),
            (Self.wine, "Version"),
        ]
        if updateBuildRevision == 0 { out.append((Self.nt, "UBR")) }
        return out
    }
}
