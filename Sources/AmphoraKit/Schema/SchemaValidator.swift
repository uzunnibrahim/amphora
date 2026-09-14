import Foundation

/// One schema violation, located by a path in the style `$.game.stores[0]`.
public struct SchemaError: Sendable, Equatable {
    public let path: String
    public let message: String
}

/// Validates a ``JSONValue`` against a JSON Schema 2020-12 document.
///
/// This is deliberately not a general JSON Schema implementation. It covers
/// the keywords `recipe.schema.json` uses and nothing more; `supportedKeywords`
/// lists them, and a test walks the real schema to fail loudly the day the
/// schema starts using one this type would silently ignore. `format` is treated
/// as an annotation, matching Python's jsonschema default, so the CI validator
/// and this one reach the same verdict.
public struct SchemaValidator: Sendable {
    public let schema: JSONValue

    public static let supportedKeywords: Set<String> = [
        // assertions
        "type", "const", "enum", "required", "properties", "additionalProperties",
        "propertyNames", "minProperties", "dependentRequired", "items", "minItems",
        "uniqueItems", "minLength", "maxLength", "pattern", "minimum", "maximum",
        "oneOf", "allOf", "if", "then", "else", "$ref",
        // annotations and structure, no validation effect
        "$schema", "$id", "$defs", "title", "description", "default", "format",
    ]

    public init(schema: JSONValue) {
        self.schema = schema
    }

    /// The recipe schema compiled into this binary.
    public static func recipeV1() -> SchemaValidator {
        // The embedded text is generated from a file json.loads() accepted, so
        // failure here means the generator is broken, not the user's input.
        let data = Data(EmbeddedSchema.recipeV1.utf8)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            preconditionFailure("embedded recipe schema is not valid JSON; rerun scripts/embed-schema.sh")
        }
        return SchemaValidator(schema: value)
    }

    public func validate(_ instance: JSONValue) -> [SchemaError] {
        var errors: [SchemaError] = []
        check(instance, against: schema, at: "$", into: &errors)
        return errors.sorted { ($0.path, $0.message) < ($1.path, $1.message) }
    }

    public func isValid(_ instance: JSONValue, against subschema: JSONValue) -> Bool {
        var errors: [SchemaError] = []
        check(instance, against: subschema, at: "$", into: &errors)
        return errors.isEmpty
    }

    // MARK: - Keywords

    private func check(_ value: JSONValue, against schema: JSONValue, at path: String, into errors: inout [SchemaError]) {
        if case .bool(let allowed) = schema {
            if !allowed { errors.append(.init(path: path, message: "False schema does not allow \(value.repr)")) }
            return
        }
        guard let s = schema.object else { return }

        func fail(_ message: String) { errors.append(.init(path: path, message: message)) }

        if let ref = s["$ref"]?.string {
            if let target = resolve(ref) {
                check(value, against: target, at: path, into: &errors)
            } else {
                fail("unresolvable $ref \(ref)")
            }
        }

        if let type = s["type"] {
            let names = type.array?.compactMap(\.string) ?? [type.string].compactMap { $0 }
            if !names.contains(where: { matches(value, type: $0) }) {
                let expected = names.count == 1 ? "'\(names[0])'" : "[" + names.map { "'\($0)'" }.joined(separator: ", ") + "]"
                fail("\(value.repr) is not of type \(expected)")
            }
        }

        if let expected = s["const"], !value.jsonEquals(expected) {
            fail("\(expected.repr) was expected")
        }

        if let options = s["enum"]?.array, !options.contains(where: value.jsonEquals) {
            fail("\(value.repr) is not one of \(JSONValue.array(options).repr)")
        }

        if case .string(let str) = value {
            let length = str.unicodeScalars.count
            if let min = s["minLength"]?.number, Double(length) < min {
                fail(min == 1 ? "\(value.repr) should be non-empty" : "\(value.repr) is too short")
            }
            if let max = s["maxLength"]?.number, Double(length) > max {
                fail("\(value.repr) is too long")
            }
            if let pattern = s["pattern"]?.string, !Self.search(pattern, in: str) {
                fail("\(value.repr) does not match \(JSONValue.string(pattern).repr)")
            }
        }

        if let n = value.number {
            if let min = s["minimum"]?.number, n < min {
                fail("\(value.repr) is less than the minimum of \(Self.format(min))")
            }
            if let max = s["maximum"]?.number, n > max {
                fail("\(value.repr) is greater than the maximum of \(Self.format(max))")
            }
        }

        if case .object(let obj) = value {
            for key in s["required"]?.array?.compactMap(\.string) ?? [] where obj[key] == nil {
                fail("'\(key)' is a required property")
            }

            let declared = s["properties"]?.object ?? [:]
            for key in obj.keys.sorted() {
                if let sub = declared[key] {
                    check(obj[key]!, against: sub, at: "\(path).\(key)", into: &errors)
                }
            }

            if let extra = s["additionalProperties"] {
                let undeclared = obj.keys.filter { declared[$0] == nil }.sorted()
                if case .bool(false) = extra {
                    if !undeclared.isEmpty {
                        let list = undeclared.map { "'\($0)'" }.joined(separator: ", ")
                        let verb = undeclared.count == 1 ? "was" : "were"
                        fail("Additional properties are not allowed (\(list) \(verb) unexpected)")
                    }
                } else {
                    for key in undeclared {
                        check(obj[key]!, against: extra, at: "\(path).\(key)", into: &errors)
                    }
                }
            }

            if let names = s["propertyNames"] {
                for key in obj.keys.sorted() {
                    check(.string(key), against: names, at: path, into: &errors)
                }
            }

            if let min = s["minProperties"]?.number, Double(obj.count) < min {
                fail(min == 1 ? "{} should be non-empty" : "\(value.repr) does not have enough properties")
            }

            for (trigger, deps) in (s["dependentRequired"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) where obj[trigger] != nil {
                for dep in deps.array?.compactMap(\.string) ?? [] where obj[dep] == nil {
                    fail("'\(dep)' is a dependency of '\(trigger)'")
                }
            }
        }

        if case .array(let items) = value {
            if let itemSchema = s["items"] {
                for (i, item) in items.enumerated() {
                    check(item, against: itemSchema, at: "\(path)[\(i)]", into: &errors)
                }
            }
            if let min = s["minItems"]?.number, Double(items.count) < min {
                fail(min == 1 ? "\(value.repr) should be non-empty" : "\(value.repr) is too short")
            }
            if s["uniqueItems"]?.bool == true {
                outer: for i in items.indices {
                    for j in items.indices where j > i && items[i].jsonEquals(items[j]) {
                        fail("\(value.repr) has non-unique elements")
                        break outer
                    }
                }
            }
        }

        if let all = s["allOf"]?.array {
            for sub in all { check(value, against: sub, at: path, into: &errors) }
        }

        if let one = s["oneOf"]?.array {
            let passing = one.filter { isValid(value, against: $0) }.count
            if passing == 0 {
                fail("\(value.repr) is not valid under any of the given schemas")
            } else if passing > 1 {
                fail("\(value.repr) is valid under each of \(passing) given schemas")
            }
        }

        if let condition = s["if"] {
            if isValid(value, against: condition) {
                if let then = s["then"] { check(value, against: then, at: path, into: &errors) }
            } else if let otherwise = s["else"] {
                check(value, against: otherwise, at: path, into: &errors)
            }
        }
    }

    // MARK: - Helpers

    private func matches(_ value: JSONValue, type: String) -> Bool {
        switch type {
        case "null": if case .null = value { return true }
        case "boolean": if case .bool = value { return true }
        case "integer": return value.isInteger
        case "number": return value.number != nil
        case "string": if case .string = value { return true }
        case "array": if case .array = value { return true }
        case "object": if case .object = value { return true }
        default: return false
        }
        return false
    }

    /// Resolves a local JSON pointer such as `#/$defs/backend`.
    private func resolve(_ ref: String) -> JSONValue? {
        guard ref.hasPrefix("#") else { return nil }
        var node = schema
        for raw in ref.dropFirst().split(separator: "/") {
            let token = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            guard let next = node[token] else { return nil }
            node = next
        }
        return node
    }

    /// JSON Schema patterns are unanchored searches, not full matches.
    static func search(_ pattern: String, in string: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(string.startIndex..., in: string)
        return regex.firstMatch(in: string, range: range) != nil
    }

    private static func format(_ n: Double) -> String {
        n.rounded() == n ? String(Int(n)) : String(n)
    }
}
