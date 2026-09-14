import Foundation

/// `ProgramData/Epic/EpicGamesLauncher/Data/Manifests/<InstallationGuid>.item`.
///
/// Only the fields Amphora needs are decoded. Field names come from real
/// manifests on the development machine.
public struct EpicInstallManifest: Decodable, Sendable, Equatable {
    /// Epic's internal code name, not the display name: RDR2 is "Heather".
    public let appName: String
    public let displayName: String
    /// Windows path.
    public let installLocation: String
    public let installSize: Int64
    /// What the launcher starts. For RDR2 this is the bootstrapper PlayRDR2.exe.
    public let launchExecutable: String
    public let mainWindowProcessName: String

    enum CodingKeys: String, CodingKey {
        case appName = "AppName"
        case displayName = "DisplayName"
        case installLocation = "InstallLocation"
        case installSize = "InstallSize"
        case launchExecutable = "LaunchExecutable"
        case mainWindowProcessName = "MainWindowProcessName"
    }

    /// The process that is the game, when it differs from what gets launched.
    /// Empty in the manifest means they are the same (Tomb Raider GOTY).
    public var gameProcess: String? {
        mainWindowProcessName.isEmpty ? nil : mainWindowProcessName
    }

    public static func parse(_ data: Data) throws -> EpicInstallManifest {
        try JSONDecoder().decode(EpicInstallManifest.self, from: data)
    }
}
