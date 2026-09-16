import Foundation

/// The text registry files Wine keeps beside a prefix (`user.reg`,
/// `system.reg`).
///
/// A section header is `[Software\\Wine\\AppDefaults\\witcher3.exe\\DllOverrides] 1789409050`,
/// followed by `#time=` and then `"name"="value"`, `"name"=dword:00000000`, or
/// `@="value"` for the key's unnamed value. Inside those quotes a backslash is
/// `\\`, a quote is `\"`, and anything non-ASCII is `\x` plus hex (verified on
/// CrossOver 26.3 and Wine 11 files).
enum WineRegistry {
    enum Value: Equatable {
        case string(String)
        case dword(UInt32)
        /// Anything else, kept as written so a reader can see what was skipped.
        case other(String)
    }

    /// A key's unnamed value, written `@=` in these files.
    static let defaultName = ""

    /// Key to values, with keys unescaped:
    /// `Software\Wine\AppDefaults\witcher3.exe\DllOverrides`.
    static func parse(_ text: String) -> [String: [String: Value]] {
        var sections: [String: [String: Value]] = [:]
        var current: String?
        // Swift counts "\r\n" as one character, so a CRLF file would not split
        // on "\n" at all; isNewline covers both.
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), let end = line.range(of: "]", options: .backwards) {
                let key = unescape(String(line[line.index(after: line.startIndex)..<end.lowerBound]))
                current = key
                if sections[key] == nil { sections[key] = [:] }
                continue
            }
            guard let key = current else { continue }
            if line.hasPrefix("@=") {
                sections[key]?[defaultName] = value(String(line.dropFirst(2)))
                continue
            }
            guard line.hasPrefix("\""), let (name, rest) = splitName(line) else { continue }
            sections[key]?[name] = value(rest)
        }
        return sections
    }

    /// Registry keys are case-insensitive, and Wine writes them however the
    /// program that created them capitalised: Steam registered
    /// `Software\Classes\steam\Shell\Open\Command` in this machine's bottle,
    /// Epic wrote the same kind of key in lower case.
    static func find(_ key: String, in sections: [String: [String: Value]]) -> [String: Value]? {
        if let exact = sections[key] { return exact }
        let wanted = key.lowercased()
        return sections.first { $0.key.lowercased() == wanted }?.value
    }

    /// The command Windows would run for a `<scheme>://` URL inside this prefix,
    /// as the store's own client registered it.
    static func urlHandler(scheme: String, prefix: URL) -> String? {
        let key = #"Software\Classes\"# + scheme + #"\shell\open\command"#
        for file in ["system.reg", "user.reg"] {
            guard let text = try? String(contentsOf: prefix.appendingPathComponent(file), encoding: .utf8) else { continue }
            if case .string(let command)? = find(key, in: parse(text))?[defaultName], !command.isEmpty {
                return command
            }
        }
        return nil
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

/// Splits a Windows command line the way a registry handler stores one:
/// `"C:\Program Files (x86)\Steam\steam.exe" -- "%1"` is three arguments, and
/// the quotes are not part of them.
enum WindowsCommand {
    static func split(_ line: String) -> [String] {
        var arguments: [String] = []
        var current = ""
        var hasToken = false
        var quoted = false
        for character in line {
            switch character {
            case "\"":
                quoted.toggle()
                hasToken = true
            case " " where !quoted:
                if hasToken { arguments.append(current) }
                current = ""
                hasToken = false
            default:
                current.append(character)
                hasToken = true
            }
        }
        if hasToken { arguments.append(current) }
        return arguments
    }
}
