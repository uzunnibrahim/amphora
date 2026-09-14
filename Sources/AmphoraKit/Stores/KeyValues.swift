import Foundation

/// Valve's KeyValues text format, as used by Steam's `.acf` and `.vdf` files.
///
/// Written against real files captured from a CrossOver bottle (see
/// Tests/AmphoraKitTests/Fixtures/steam), not against a spec: quoted keys and
/// values separated by tabs, nested `{ }` blocks, and backslash escapes in
/// paths such as `C:\\Program Files (x86)\\Steam`.
public enum KeyValues: Sendable, Equatable {
    case value(String)
    case block([Entry])

    public struct Entry: Sendable, Equatable {
        public let key: String
        public let value: KeyValues
    }

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    /// First entry with this key. Steam is inconsistent about key case, so the
    /// lookup is case-insensitive.
    public subscript(key: String) -> KeyValues? {
        guard case .block(let entries) = self else { return nil }
        return entries.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    public var string: String? {
        if case .value(let s) = self { return s }
        return nil
    }

    public var entries: [Entry] {
        if case .block(let e) = self { return e }
        return []
    }

    /// Parses a whole file into a block holding its top-level entries.
    public static func parse(_ text: String) throws -> KeyValues {
        var tokens = try tokenize(text)[...]
        let entries = try parseEntries(&tokens, nested: false)
        return .block(entries)
    }

    private enum Token: Equatable {
        case open, close, string(String)
    }

    private static func parseEntries(_ tokens: inout ArraySlice<Token>, nested: Bool) throws -> [Entry] {
        var entries: [Entry] = []
        while let token = tokens.popFirst() {
            switch token {
            case .close:
                guard nested else { throw ParseError(description: "unbalanced '}'") }
                return entries
            case .open:
                throw ParseError(description: "block without a key")
            case .string(let key):
                switch tokens.popFirst() {
                case .string(let value):
                    entries.append(Entry(key: key, value: .value(value)))
                case .open:
                    entries.append(Entry(key: key, value: .block(try parseEntries(&tokens, nested: true))))
                case .close, nil:
                    throw ParseError(description: "key '\(key)' has no value")
                }
            }
        }
        if nested { throw ParseError(description: "unterminated block") }
        return entries
    }

    private static func tokenize(_ text: String) throws -> [Token] {
        var tokens: [Token] = []
        var chars = text.unicodeScalars[...]
        while let c = chars.first {
            switch c {
            case " ", "\t", "\n", "\r":
                chars.removeFirst()
            case "{":
                chars.removeFirst(); tokens.append(.open)
            case "}":
                chars.removeFirst(); tokens.append(.close)
            case "/" where chars.dropFirst().first == "/":
                while let n = chars.first, n != "\n" { chars.removeFirst() }
            case "\"":
                chars.removeFirst()
                var out = String.UnicodeScalarView()
                var closed = false
                while let n = chars.popFirst() {
                    if n == "\"" { closed = true; break }
                    if n == "\\", let escaped = chars.popFirst() {
                        switch escaped {
                        case "n": out.append("\n")
                        case "t": out.append("\t")
                        default: out.append(escaped) // \\ and \"
                        }
                    } else {
                        out.append(n)
                    }
                }
                guard closed else { throw ParseError(description: "unterminated string") }
                tokens.append(.string(String(out)))
            default:
                var out = String.UnicodeScalarView()
                while let n = chars.first, !" \t\r\n{}\"".unicodeScalars.contains(n) {
                    out.append(n); chars.removeFirst()
                }
                tokens.append(.string(String(out)))
            }
        }
        return tokens
    }
}
