import Foundation
import Testing
@testable import AmphoraKit

@Suite("Conditions")
struct ConditionTests {
    @Test func annoShimSwitchesOffAt26_3() throws {
        let c = try Condition("engine.version < 26.3.0")
        #expect(c.evaluate(in: .init(engineVersion: "26.2.1")) == true)
        #expect(c.evaluate(in: .init(engineVersion: "26.3.0")) == false)
        #expect(c.evaluate(in: .init()) == nil, "no engine installed means unknown, not false")
    }

    @Test func versionsCompareSemantically() {
        #expect(Version.compare("26.10.0", "26.3.0") == .orderedDescending)
        #expect(Version.compare("26.3.0.39832", "26.3.0") == .orderedDescending)
        #expect(Version.compare("26.3", "26.3.0") == .orderedSame)
        #expect(Version.compare("3.0-3", "3.0-2") == .orderedDescending)
    }

    @Test func oneFalseTermSettlesAnAndChainEvenWithUnknowns() throws {
        let c = try Condition("engine.backend == gptk and engine.version >= 3.0")
        #expect(c.evaluate(in: .init(engineBackend: "crossover")) == false)
        #expect(c.evaluate(in: .init(engineBackend: "gptk")) == nil)
        #expect(c.evaluate(in: .init(engineVersion: "3.0-3", engineBackend: "gptk")) == true)
    }

    @Test(arguments: ["chip < m4-pro", "foo.bar == x", "", "engine.version <", "engine.version < 26 and "])
    func rejectsMalformed(_ text: String) {
        #expect(throws: Condition.ParseError.self) { try Condition(text) }
    }
}
