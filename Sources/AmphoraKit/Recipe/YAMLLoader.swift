import Foundation
import Yams

/// Loads YAML into ``JSONValue`` with the same scalar typing PyYAML uses, so a
/// recipe that passes `tools/validate.py` in CI also passes `amphora verify`.
public enum YAMLLoader {
    public struct LoadError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func load(_ text: String) throws -> JSONValue {
        let node: Node?
        do {
            node = try Yams.compose(yaml: text)
        } catch {
            throw LoadError(description: "not parseable as YAML: \(error)")
        }
        guard let node else { return .null }
        return convert(node)
    }

    public static func load(contentsOf url: URL) throws -> JSONValue {
        try load(String(contentsOf: url, encoding: .utf8))
    }

    private static func convert(_ node: Node) -> JSONValue {
        switch node {
        case .scalar(let scalar):
            // Quoted scalars are always strings, whatever they look like:
            // "2026-09-03" and "Y" must not turn into a date or a boolean.
            if scalar.style != .plain {
                return .string(scalar.string)
            }
            // Tag.name is internal in Yams 6; the resolved tag's raw value is not.
            switch node.tag.rawValue {
            case Tag.Name.null.rawValue:
                return .null
            case Tag.Name.bool.rawValue:
                return node.bool.map(JSONValue.bool) ?? .string(scalar.string)
            case Tag.Name.int.rawValue:
                return node.int.map(JSONValue.int) ?? .string(scalar.string)
            case Tag.Name.float.rawValue:
                return node.float.map(JSONValue.double) ?? .string(scalar.string)
            case Tag.Name.timestamp.rawValue:
                return .unsupported(tag: "timestamp", text: scalar.string)
            default:
                return .string(scalar.string)
            }

        case .mapping(let mapping):
            var dict: [String: JSONValue] = [:]
            for (key, value) in mapping {
                dict[key.scalar?.string ?? "\(key)"] = convert(value)
            }
            return .object(dict)

        case .sequence(let sequence):
            return .array(sequence.map(convert))

        default:
            return .unsupported(tag: "alias", text: "\(node)")
        }
    }
}
