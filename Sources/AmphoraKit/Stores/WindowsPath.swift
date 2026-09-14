import Foundation

/// Maps Windows paths inside a prefix to host paths.
public enum WindowsPath {
    /// Resolves `C:\Program Files\Epic Games` against a prefix by following the
    /// prefix's own `dosdevices/<letter>:` link, which is how Wine itself maps
    /// drives (verified in CrossOver bottles: `c: -> ../drive_c`, `z: -> /`).
    /// Returns nil for a drive the prefix does not define.
    public static func hostURL(for windowsPath: String, prefix: URL) -> URL? {
        let scalars = Array(windowsPath)
        guard scalars.count >= 2, scalars[1] == ":", scalars[0].isLetter else { return nil }
        let letter = scalars[0].lowercased()
        let device = prefix.appendingPathComponent("dosdevices/\(letter):")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: device.path) else { return nil }

        let driveRoot = target.hasPrefix("/")
            ? URL(fileURLWithPath: target)
            : prefix.appendingPathComponent("dosdevices").appendingPathComponent(target).standardizedFileURL

        let rest = windowsPath.dropFirst(2)
            .split(whereSeparator: { $0 == "\\" || $0 == "/" })
            .map(String.init)
        return rest.reduce(driveRoot) { $0.appendingPathComponent($1) }
    }
}
