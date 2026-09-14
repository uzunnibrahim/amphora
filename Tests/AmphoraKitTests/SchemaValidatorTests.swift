import Foundation
import Testing
@testable import AmphoraKit

@Suite("Schema validator")
struct SchemaValidatorTests {
    private func schema(_ json: String) -> SchemaValidator {
        SchemaValidator(schema: try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    }

    @Test("embedded schema is the one in amphora-recipes", .enabled(if: TestPaths.recipesRepo != nil))
    func embeddedSchemaInSync() throws {
        let url = TestPaths.recipesRepo!.appendingPathComponent("schema/recipe.schema.json")
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        #expect(
            onDisk.trimmingCharacters(in: .newlines) == EmbeddedSchema.recipeV1.trimmingCharacters(in: .newlines),
            "schema drifted: run scripts/embed-schema.sh"
        )
    }

    /// The validator implements a subset of JSON Schema. If the schema starts
    /// using a keyword outside it, that keyword would be silently ignored and
    /// the Swift validator would accept what CI rejects.
    @Test("schema uses only keywords this validator implements")
    func keywordCoverage() {
        var unsupported: Set<String> = []
        func visit(_ node: JSONValue) {
            guard let obj = node.object else { return }
            for (key, value) in obj {
                if !SchemaValidator.supportedKeywords.contains(key) { unsupported.insert(key) }
                switch key {
                case "properties", "$defs":
                    value.object?.values.forEach(visit)
                case "items", "additionalProperties", "propertyNames", "if", "then", "else":
                    visit(value)
                case "oneOf", "allOf":
                    value.array?.forEach(visit)
                default:
                    break
                }
            }
        }
        visit(SchemaValidator.recipeV1().schema)
        #expect(unsupported.isEmpty, "unsupported keywords: \(unsupported.sorted())")
    }

    @Test func additionalPropertiesFalseNamesTheExtraKey() {
        let v = schema(#"{"type":"object","properties":{"a":{}},"additionalProperties":false}"#)
        let errors = v.validate(.object(["a": .int(1), "b": .int(2)]))
        #expect(errors == [SchemaError(path: "$", message: "Additional properties are not allowed ('b' was unexpected)")])
    }

    @Test func dependentRequired() {
        let v = schema(#"{"dependentRequired":{"observed_fps":["measured_with"]}}"#)
        #expect(v.validate(.object(["observed_fps": .int(40)])).map(\.message) == ["'measured_with' is a dependency of 'observed_fps'"])
        #expect(v.validate(.object(["observed_fps": .int(40), "measured_with": .string("HUD")])).isEmpty)
    }

    @Test func oneOfRejectsNoneAndMany() {
        let v = schema(#"{"oneOf":[{"type":"integer"},{"type":"number"}]}"#)
        #expect(v.validate(.string("x")).map(\.message) == ["'x' is not valid under any of the given schemas"])
        #expect(v.validate(.int(3)).count == 1, "3 is both integer and number, so oneOf must fail")
        #expect(v.validate(.double(2.5)).isEmpty)
    }

    @Test func constComparesNumbersByValue() {
        let v = schema(#"{"const":1}"#)
        #expect(v.validate(.double(1.0)).isEmpty)
        #expect(!v.validate(.string("1")).isEmpty)
    }

    @Test func patternIsAnUnanchoredSearch() {
        let v = schema(#"{"pattern":"^https://"}"#)
        #expect(v.validate(.string("https://github.com")).isEmpty)
        #expect(v.validate(.string("http://mega.nz")).map(\.message) == ["'http://mega.nz' does not match '^https://'"])
        #expect(schema(#"{"pattern":"b"}"#).validate(.string("abc")).isEmpty)
    }

    @Test func ifThenAppliesOnlyWhenIfHolds() {
        let v = schema(#"{"if":{"properties":{"store":{"const":"steam"}},"required":["store"]},"then":{"required":["steam_appid"]}}"#)
        #expect(v.validate(.object(["store": .string("steam")])).map(\.message) == ["'steam_appid' is a required property"])
        #expect(v.validate(.object(["store": .string("epic")])).isEmpty)
    }

    @Test func booleanIsNotAnInteger() {
        #expect(!schema(#"{"type":"integer"}"#).validate(.bool(true)).isEmpty)
    }
}
