import Foundation
import Testing
@testable import AmphoraKit

@Suite("Accounts and game settings")
struct AccountAndGameSettingsTests {
    /// Synthetic, shaped like the real file's keys; no real account data.
    let loginUsers = """
    "users"
    {
    \t"76561198000000000"
    \t{
    \t\t"AccountName"\t\t"someone"
    \t\t"PersonaName"\t\t"Geralt"
    \t\t"RememberPassword"\t\t"1"
    \t\t"MostRecent"\t\t"1"
    \t}
    }
    """

    @Test func steamGivesOnlyTheNicknameAndRememberFlag() {
        let state = AccountScanner.steamState(loginUsers: loginUsers)
        #expect(state == .signedIn(displayName: "Geralt", remembered: true))
        #expect(!"\(state)".contains("someone"))
        #expect(!"\(state)".contains("76561198000000000"))
        #expect(AccountScanner.steamState(loginUsers: "\"users\"\n{\n}") == .notSignedIn)
    }

    @Test func epicChecksRememberMeWithoutReadingTheToken() {
        let signedIn = """
        [Launcher]
        LastActiveVersion=20.1.4
        [RememberMe]
        Enable=True
        Data=secret-token-value
        """
        let state = AccountScanner.epicState(gameUserSettings: signedIn)
        #expect(state == .signedIn(displayName: nil, remembered: true))
        #expect(!"\(state)".contains("secret"))
        #expect(AccountScanner.epicState(gameUserSettings: "[RememberMe]\nEnable=True\nData=\n") == .notSignedIn)
        #expect(AccountScanner.epicState(gameUserSettings: "[RememberMe]\nEnable=False\nData=x\n") == .notSignedIn)
    }

    @Test func gameSettingsRoundTripAndFallBackToVerifiedDefaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("amphora-games-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("games.json")
        let witcher = InstalledGame(store: .steam, name: "The Witcher 3", steamAppID: 292030, epicAppName: nil,
                                    installURL: nil, installWindowsPath: nil, sizeBytes: nil, launchExecutable: nil,
                                    gameProcess: nil, downloadIncomplete: false)
        #expect(GameSettingsStore.settings(for: witcher, in: GameSettingsStore.load(from: file)).launchArguments == ["--launcher-skip"])
        // A recipe's own launch arguments win over the built-in default.
        #expect(GameSettingsStore.settings(for: witcher, in: [:], recipeDefault: ["--from-recipe"]).launchArguments == ["--from-recipe"])

        try GameSettingsStore.save(["steam:292030": GameSettings(launchArguments: ["--launcher-skip", "-dx11"])], to: file)
        let loaded = GameSettingsStore.load(from: file)
        #expect(GameSettingsStore.settings(for: witcher, in: loaded).launchArguments == ["--launcher-skip", "-dx11"])
    }
}
