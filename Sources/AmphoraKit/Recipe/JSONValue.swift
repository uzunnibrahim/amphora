import Foundation

/// A JSON-shaped value.
///
/// Recipes are YAML on disk but are validated against a JSON Schema, so the
/// recipe document and the schema itself are both normalised into this type.
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
    /// A YAML scalar that JSON has no spelling for, such as an unquoted
    /// timestamp. It fails every type check, which is what PyYAML plus
    /// jsonschema does with the same input, so both validators agree.
    case unsupported(tag: String, text: String)

    public subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    /// Integers and doubles both, since JSON Schema does not tell them apart
    /// for numeric keywords.
    public var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }

    /// The number as an `Int`, when it is one. `Int(_:)` on a double traps
    /// outside Int's range, and a recipe is free to say `1.0e+30`.
    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(exactly: d)
        default: return nil
        }
    }

    /// JSON Schema's notion of integer, under which 1.0 counts.
    public var isInteger: Bool {
        switch self {
        case .int: return true
        case .double(let d): return d.isFinite && d.rounded() == d
        default: return false
        }
    }

    /// Name used in validation messages.
    public var typeName: String {
        switch self {
        case .null: return "null"
        case .bool: return "boolean"
        case .int: return "integer"
        case .double: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        case .unsupported(let tag, _): return tag
        }
    }

    /// Equality as JSON Schema defines it for const, enum and uniqueItems:
    /// numbers compare by value, so 1 equals 1.0.
    public func jsonEquals(_ other: JSONValue) -> Bool {
        switch (self, other) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case (.int, _), (.double, _):
            guard let a = number, let b = other.number else { return false }
            return a == b
        case let (.array(a), .array(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.jsonEquals($1) }
        case let (.object(a), .object(b)):
            guard a.count == b.count else { return false }
            return a.allSatisfy { key, value in b[key].map(value.jsonEquals) ?? false }
        default:
            return false
        }
    }

    /// Short rendering for error messages, in the style jsonschema uses.
    public var repr: String {
        switch self {
        case .null: return "None"
        case .bool(let b): return b ? "True" : "False"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s): return Self.pythonRepr(s)
        case .array(let a): return "[" + a.map(\.repr).joined(separator: ", ") + "]"
        case .object: return "{…}"
        case .unsupported(_, let text): return text
        }
    }
}

extension JSONValue {
    /// Python's `repr()` for a string, which is what jsonschema puts in its
    /// messages: single quotes unless the text contains one and no double
    /// quote, backslashes doubled. Matching it keeps `amphora verify` output
    /// line-for-line identical to `tools/validate.py`.
    static func pythonRepr(_ s: String) -> String {
        let useDouble = s.contains("'") && !s.contains("\"")
        var out = ""
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "'" where !useDouble: out += "\\'"
            default: out.append(ch)
            }
        }
        return useDouble ? "\"\(out)\"" : "'\(out)'"
    }
}

extension JSONValue: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }
}
