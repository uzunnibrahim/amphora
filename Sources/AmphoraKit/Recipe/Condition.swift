import Foundation

/// A recipe guard such as `engine.version < 26.3.0`.
///
/// Grammar, identical to the schema's pattern: `TERM (' and ' TERM)*` where
/// `TERM := field OP value`. Evaluation is three-valued: a condition over a
/// fact the machine cannot supply (no engine installed, say) is neither true
/// nor false, and callers must say so instead of guessing.
public struct Condition: Sendable, Equatable, CustomStringConvertible {
    public enum Field: String, Sendable, CaseIterable {
        case engineVersion = "engine.version"
        case engineBackend = "engine.backend"
        case graphicsStack = "graphics.stack"
        case graphicsVersion = "graphics.version"
        case macosVersion = "macos.version"
        case chip

        var isVersion: Bool {
            switch self {
            case .engineVersion, .graphicsVersion, .macosVersion: return true
            case .engineBackend, .graphicsStack, .chip: return false
            }
        }
    }

    public enum Operator: String, Sendable, CaseIterable {
        case lessOrEqual = "<="
        case greaterOrEqual = ">="
        case equal = "=="
        case notEqual = "!="
        case less = "<"
        case greater = ">"
    }

    public struct Term: Sendable, Equatable {
        public let field: Field
        public let op: Operator
        public let value: String
    }

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public let terms: [Term]
    public let description: String

    public init(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !trimmed.isEmpty, !parts.contains(where: \.isEmpty) else {
            throw ParseError(description: "empty term in condition '\(text)'")
        }
        let termPattern = try! NSRegularExpression(pattern: #"^([a-z.]+)\s*(<=|>=|==|!=|<|>)\s*([A-Za-z0-9_.+-]+)$"#)

        terms = try parts.map { part in
            let range = NSRange(part.startIndex..., in: part)
            guard let m = termPattern.firstMatch(in: part, range: range),
                  let fieldRange = Range(m.range(at: 1), in: part),
                  let opRange = Range(m.range(at: 2), in: part),
                  let valueRange = Range(m.range(at: 3), in: part)
            else {
                throw ParseError(description: "cannot parse '\(part)' -- expected FIELD OP VALUE")
            }
            guard let field = Field(rawValue: String(part[fieldRange])) else {
                let known = Field.allCases.map(\.rawValue).joined(separator: ", ")
                throw ParseError(description: "unknown field '\(part[fieldRange])' (known: \(known))")
            }
            let op = Operator(rawValue: String(part[opRange]))!
            if !field.isVersion, op != .equal, op != .notEqual {
                throw ParseError(description: "\(field.rawValue) is not a version, so only == and != apply")
            }
            return Term(field: field, op: op, value: String(part[valueRange]))
        }
        description = trimmed
    }

    /// Facts about the machine a condition is evaluated against. Any of them
    /// may be unknown.
    public struct Context: Sendable {
        public var engineVersion: String?
        public var engineBackend: String?
        public var graphicsStack: String?
        public var graphicsVersion: String?
        public var macosVersion: String?
        public var chip: String?

        public init(engineVersion: String? = nil, engineBackend: String? = nil, graphicsStack: String? = nil,
                    graphicsVersion: String? = nil, macosVersion: String? = nil, chip: String? = nil) {
            self.engineVersion = engineVersion
            self.engineBackend = engineBackend
            self.graphicsStack = graphicsStack
            self.graphicsVersion = graphicsVersion
            self.macosVersion = macosVersion
            self.chip = chip
        }

        func value(of field: Field) -> String? {
            switch field {
            case .engineVersion: return engineVersion
            case .engineBackend: return engineBackend
            case .graphicsStack: return graphicsStack
            case .graphicsVersion: return graphicsVersion
            case .macosVersion: return macosVersion
            case .chip: return chip
            }
        }
    }

    /// `true` or `false` when every fact is known; `nil` when an unknown fact
    /// could change the answer. A single false term settles an `and` chain.
    public func evaluate(in context: Context) -> Bool? {
        var sawUnknown = false
        for term in terms {
            guard let actual = context.value(of: term.field) else {
                sawUnknown = true
                continue
            }
            if !Self.holds(term, actual: actual) { return false }
        }
        return sawUnknown ? nil : true
    }

    private static func holds(_ term: Term, actual: String) -> Bool {
        let order: ComparisonResult = term.field.isVersion
            ? Version.compare(actual, term.value)
            : (actual == term.value ? .orderedSame : .orderedAscending)
        switch term.op {
        case .less: return order == .orderedAscending
        case .lessOrEqual: return order != .orderedDescending
        case .greater: return order == .orderedDescending
        case .greaterOrEqual: return order != .orderedAscending
        case .equal: return order == .orderedSame
        case .notEqual: return order != .orderedSame
        }
    }
}

/// Semantic version comparison: `26.10.0 > 26.3.0`, and `26.3.0.39832 > 26.3.0`.
/// A word where the other side has a number is a pre-release, and sorts below
/// it: `4.6.4-beta.1 < 4.6.4`.
public enum Version {
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let lhs = components(a), rhs = components(b)
        for i in 0..<max(lhs.count, rhs.count) {
            let x = i < lhs.count ? lhs[i] : "0"
            let y = i < rhs.count ? rhs[i] : "0"
            if let xi = Int(x), let yi = Int(y) {
                if xi != yi { return xi < yi ? .orderedAscending : .orderedDescending }
            } else if x != y {
                switch (Int(x) != nil, Int(y) != nil) {
                case (true, false): return .orderedDescending
                case (false, true): return .orderedAscending
                default: return x < y ? .orderedAscending : .orderedDescending
                }
            }
        }
        return .orderedSame
    }

    private static func components(_ version: String) -> [String] {
        version.split(whereSeparator: { ".-_".contains($0) }).map(String.init)
    }
}
