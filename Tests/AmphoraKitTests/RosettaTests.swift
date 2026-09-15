import Testing
@testable import AmphoraKit

@Suite("Rosetta")
struct RosettaTests {
    @Test func requireThrowsAClearMessageWhenIntelCodeCannotRun() {
        #expect(throws: Rosetta.MissingError.self) { try Rosetta.require(check: { false }) }
        #expect(Rosetta.MissingError().description.contains("softwareupdate --install-rosetta --agree-to-license"))
    }

    @Test func requirePassesWhenIntelCodeRuns() throws {
        try Rosetta.require(check: { true })
    }
}
