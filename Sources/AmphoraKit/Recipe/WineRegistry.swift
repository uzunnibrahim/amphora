import Foundation

/// The text registry files Wine keeps beside a prefix (`user.reg`,
/// `system.reg`).
///
/// A section header is `[Software\\Wine\\AppDefaults\\witcher3.exe\\DllOverrides] 1789409050`,
/// followed by `#time=` and then `"name"="value"` or `"name"=dword:00000000`.
/// Inside those quotes a backslash is `\\`, a quote is `\"`, and anything
/// non-ASCII is `\x` plus hex (verified on CrossOver 26.3 and Wine 11 files).
enum WineRegistry {
    enum Value: Equatable {
        case string(String)
        case dword(UInt32)
        /// Anything else, kept as written so a reader can see what was skipped.
        case other(String)
    }

    /// Key to values, with keys unescaped:
    /// `Software\Wine\AppDefaults\witcher3.exe\DllOverrides`.
    static func parse(_ text: String) -> [String: [String: Value]] {
        var sections: [String: [String: Value]] = [:]
        var current: String?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), let end = line.range(of: "]", options: .backwards) {
                let key = unescape(String(line[line.index(after: line.startIndex)..<end.lowerBound]))
                current = key
                if sections[key] == nil { sections[key] = [:] }
                continue
            }
            guard let key = current, line.hasPrefix("\""), let (name, rest) = splitName(line) else { continue }
            sections[key]?[name] = value(rest)
        }
        return sections
    }

    /// The `"name"` at the start of a line, and whatever follows the `=`.
    private static func splitName(_ line: String) -> (name: String, rest: String)? {
        var raw = ""
        var index = line.index(after: line.startIndex)
        var escaped = false
        while index < line.endIndex {
            let character = line[index]
            if escaped {
                raw.append(character)
                escaped = false
            } else if character == "\\" {
                raw.append(character)
                escaped = true
            } else if character == "\"" {
                let afterQuote = line.index(after: index)
                guard afterQuote < line.endIndex, line[afterQuote] == "=" else { return nil }
                return (unescape(raw), String(line[line.index(after: afterQuote)...]))
            } else {
                raw.append(character)
            }
            index = line.index(after: index)
        }
        return nil
    }

    private static func value(_ text: String) -> Value {
        if text.hasPrefix("\"") {
            var raw = ""
            var escaped = false
            for character in text.dropFirst() {
                if escaped {
                    raw.append(character)
                    escaped = false
                } else if character == "\\" {
                    raw.append(character)
                    escaped = true
                } else if character == "\"" {
                    return .string(unescape(raw))
                } else {
                    raw.append(character)
                }
            }
            return .string(unescape(raw))
        }
        if text.hasPrefix("dword:"), let number = UInt32(text.dropFirst("dword:".count), radix: 16) {
            return .dword(number)
        }
        return .other(text)
    }

    static func unescape(_ raw: String) -> String {
        var out = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            let character = raw[index]
            guard character == "\\", raw.index(after: index) < raw.endIndex else {
                out.append(character)
                index = raw.index(after: index)
                continue
            }
            let next = raw.index(after: index)
            switch raw[next] {
            case "x":
                let start = raw.index(after: next)
                let digits = raw[start...].prefix { $0.isHexDigit }.prefix(4)
                if let code = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                    index = raw.index(start, offsetBy: digits.count)
                } else {
                    out.append("x")
                    index = raw.index(after: next)
                }
            case "n":
                out.append("\n")
                index = raw.index(after: next)
            case "r":
                out.append("\r")
                index = raw.index(after: next)
            case "0":
                out.append("\0")
                index = raw.index(after: next)
            default:
                out.append(raw[next])
                index = raw.index(after: next)
            }
        }
        return out
    }
}
