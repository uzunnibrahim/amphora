import Foundation

public struct Finding: Sendable, Equatable {
    public enum Severity: String, Sendable {
        case error
        case warning
    }

    public let severity: Severity
    public let location: String
    public let message: String
}

public struct RecipeReport: Sendable {
    public let file: URL
    public let findings: [Finding]

    public var errors: [Finding] { findings.filter { $0.severity == .error } }
    public var warnings: [Finding] { findings.filter { $0.severity == .warning } }
}

/// Schema validation plus the lint rules that keep the recipe repo online.
///
/// This is the Swift port of `amphora-recipes/tools/validate.py`, and the two
/// must reach the same verdict on the same file: CI runs the Python one so that
/// contributors need no Swift toolchain, and users run this one because it is
/// already inside the binary they have. Messages match the Python wording.
public struct RecipeVerifier: Sendable {
    public var staleDays: Int
    /// Injected so staleness tests do not depend on the day they run.
    public var today: DateComponents

    private let schema = SchemaValidator.recipeV1()

    public init(staleDays: Int = 180, today: DateComponents = Calendar.current.dateComponents([.year, .month, .day], from: Date())) {
        self.staleDays = staleDays
        self.today = today
    }

    public func verify(fileAt url: URL) -> RecipeReport {
        let name = url.lastPathComponent
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return RecipeReport(file: url, findings: [.init(severity: .error, location: name, message: "cannot read file")])
        }
        return RecipeReport(file: url, findings: verify(text: text, fileName: name))
    }

    public func verify(text: String, fileName name: String) -> [Finding] {
        var errors: [Finding] = []
        var warnings: [Finding] = []
        func error(_ at: String, _ msg: String) { errors.append(.init(severity: .error, location: at, message: msg)) }
        func warn(_ at: String, _ msg: String) { warnings.append(.init(severity: .warning, location: at, message: msg)) }

        let doc: JSONValue
        do {
            doc = try YAMLLoader.load(text)
        } catch {
            return [.init(severity: .error, location: name, message: "\(error)")]
        }
        guard case .object = doc else {
            return [.init(severity: .error, location: name, message: "top level must be a mapping")]
        }

        for e in schema.validate(doc) {
            error("\(name): \(e.path)", e.message)
        }

        lint(doc, rawText: text, name: name, error: error, warn: warn)
        return errors + warnings
    }

    // MARK: - Lint

    private func lint(_ doc: JSONValue, rawText: String, name: String,
                      error: (String, String) -> Void, warn: (String, String) -> Void) {
        let lowered = rawText.lowercased()

        for pattern in Rules.forbiddenTerms {
            if let hit = Rules.firstMatch(pattern, in: lowered) {
                error(name, "forbidden term '\(hit)' -- recipes never carry cracks, DRM circumvention or anti-cheat bypasses")
            }
        }

        if let id = doc["id"]?.string, !id.isEmpty, name != "\(id).yaml" {
            error(name, "id '\(id)' requires the filename \(id).yaml")
        }

        for (i, art) in (doc["artifacts"]?.array ?? []).enumerated() {
            let at = "\(name): artifacts[\(i)]"
            let url = (art["url"]?.string ?? "").lowercased()
            for host in Rules.forbiddenURLHosts where url.contains(host) {
                error(at, "url points at \(host), a game-content host")
            }
            if art["license"]?.string?.isEmpty ?? true {
                warn(at, "no license field -- redistribution questions cannot be answered without downloading the file")
            }
            if let dest = art["install_to"]?.string, !dest.isEmpty, art["backup_original_as"]?.string?.isEmpty ?? true {
                let lower = dest.lowercased()
                if [".dll", ".exe", ".ini", ".cfg"].contains(where: lower.hasSuffix) {
                    let file = dest.split(separator: "/").last.map(String.init) ?? dest
                    warn(at, "overwrites \(file) with no backup_original_as -- uninstall will not be reversible")
                }
            }
        }

        if let backend = doc["requires"]?["engine"]?["backend"]?.string, let why = Rules.unimplementableBackends[backend] {
            error("\(name): requires.engine.backend", "'\(backend)' cannot be applied -- \(why)")
        }

        let gfx = doc["requires"]?["graphics"]
        let stacks: [String] = gfx?["stack"]?.array?.compactMap(\.string) ?? [gfx?["stack"]?.string].compactMap { $0 }
        if let level = gfx?["d3d_feature_level"]?.string, level == "d3d12" || level == "d3d12-only" {
            for st in stacks where Rules.noD3D12Stacks.contains(st) {
                error("\(name): requires.graphics.stack", "\(st) exposes no D3D12 adapter, so it cannot run a d3d12 game")
            }
        }

        for (i, prof) in (doc["profiles"]?.array ?? []).enumerated() {
            let st = prof["graphics_stack"]?.string
            if stacks.count > 1, st == nil {
                error("\(name): profiles[\(i)]", "recipe lists \(stacks.count) graphics stacks, so this profile must name the one it was measured with")
            } else if let st, !stacks.contains(st) {
                error("\(name): profiles[\(i)].graphics_stack", "'\(st)' is not among requires.graphics.stack (\(stacks.joined(separator: ", ")))")
            }
        }

        if let keep = doc["prefix"]?["must_stay_enabled"]?.array, !keep.isEmpty {
            let claims = (doc["sources"]?.array ?? []).compactMap { $0["claim"]?.string }.joined(separator: " ").lowercased()
            let unverified = (doc["unverified"]?.array ?? []).compactMap { $0["path"]?.string }.joined(separator: " ")
            for dll in keep.compactMap(\.string) where !claims.contains(dll.lowercased()) && !unverified.contains("must_stay_enabled") {
                warn("\(name): prefix.must_stay_enabled", "'\(dll)' has no matching sources[] claim and is not listed in unverified[] -- an unexplained entry gets removed by someone later")
            }
        }

        for (i, edit) in (doc["game_files"]?.array ?? []).enumerated() {
            let at = "\(name): game_files[\(i)]"
            let path = edit["path"]?.string ?? ""
            if path.contains("..") {
                error(at, "path '\(path)' walks out of the directory it names")
            }
            if !(path.hasPrefix("$GAME_DIR") || path.hasPrefix("$APP_DATA")) {
                error(at, "path '\(path)' is not one of the game's own files -- v1 allows $GAME_DIR and $APP_DATA only")
            }
            if edit["from"]?.string == edit["to"]?.string {
                error(at, "from and to are the same value, so the edit does nothing")
            }
            if edit["backup_as"]?.string?.isEmpty ?? true {
                warn(at, "no backup_as -- the edit cannot be undone from the recipe")
            }
        }

        if let target = doc["launch"]?["target"], target["kind"]?.string == "steam_app" {
            let appids = Set((doc["game"]?["stores"]?.array ?? []).compactMap { $0["steam_appid"]?.number.map { Int($0) } })
            let wanted = target["steam_appid"]?.number.map { Int($0) }
            if wanted == nil || !appids.contains(wanted!) {
                let known = appids.sorted().map(String.init).joined(separator: ", ")
                error("\(name): launch.target.steam_appid",
                      "\(wanted.map(String.init) ?? "None") is not among the game's Steam entries (\(known.isEmpty ? "none" : known))")
            }
        }

        let strings = Self.walkStrings(doc)
        for (path, value) in strings {
            for variable in Rules.variables(in: value) where !Rules.knownVariables.contains(variable) {
                error("\(name): \(path)", "unknown variable $\(variable) (known: \(Rules.knownVariables.sorted().joined(separator: ", ")))")
            }
        }
        for (path, value) in strings {
            for (pattern, what) in Rules.privacyPatterns where Rules.firstMatch(pattern, in: value) != nil {
                error("\(name): \(path)", "looks like a \(what)")
            }
        }

        for (i, entry) in (doc["unverified"]?.array ?? []).enumerated() {
            guard let path = entry["path"]?.string else { continue }
            if Self.resolve(path, in: doc) == nil {
                error("\(name): unverified[\(i)]", "path '\(path)' does not resolve -- the claim it tracked is gone")
            }
        }

        for (i, prof) in (doc["profiles"]?.array ?? []).enumerated() {
            let at = "\(name): profiles[\(i)]"
            guard let raw = prof["verified_on"]?.string, let days = daysSince(raw) else {
                error(at, "verified_on is not a valid ISO date")
                continue
            }
            if days < 0 {
                error(at, "verified_on \(raw) is in the future")
            } else if days > staleDays {
                warn(at, "verified_on \(raw) is \(days) days old (threshold \(staleDays)) -- needs re-measuring")
            }
        }

        for (i, src) in (doc["sources"]?.array ?? []).enumerated() {
            let at = "\(name): sources[\(i)]"
            guard let raw = src["accessed_on"]?.string, let days = daysSince(raw) else {
                error(at, "accessed_on is not a valid ISO date")
                continue
            }
            if days < 0 { error(at, "accessed_on \(raw) is in the future") }
        }

        if let open = doc["unverified"]?.array, !open.isEmpty {
            warn(name, "\(open.count) unverified claim(s) -- not ready to be marked stable")
        }
    }

    // MARK: - Helpers

    /// Every string in the document with its path, keys sorted so output is stable.
    static func walkStrings(_ node: JSONValue, path: String = "$") -> [(String, String)] {
        switch node {
        case .object(let dict):
            return dict.keys.sorted().flatMap { walkStrings(dict[$0]!, path: "\(path).\($0)") }
        case .array(let items):
            return items.enumerated().flatMap { walkStrings($1, path: "\(path)[\($0)]") }
        case .string(let s):
            return [(path, s)]
        default:
            return []
        }
    }

    /// Resolves `prefix.must_stay_enabled[0]` against the document.
    public static func resolve(_ dotted: String, in doc: JSONValue) -> JSONValue? {
        let token = try! NSRegularExpression(pattern: #"[^.\[\]]+|\[\d+\]"#)
        var node = doc
        for m in token.matches(in: dotted, range: NSRange(dotted.startIndex..., in: dotted)) {
            let part = String(dotted[Range(m.range, in: dotted)!])
            if part.hasPrefix("[") {
                guard let idx = Int(part.dropFirst().dropLast()), let items = node.array, idx < items.count else { return nil }
                node = items[idx]
            } else {
                guard let next = node[part] else { return nil }
                node = next
            }
        }
        return node
    }

    /// Whole days from `yyyy-MM-dd` to today; negative when in the future,
    /// nil when not a real calendar date.
    private func daysSince(_ iso: String) -> Int? {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let given = DateComponents(year: y, month: m, day: d)
        guard given.isValidDate(in: utc), let then = utc.date(from: given),
              let now = utc.date(from: DateComponents(year: today.year, month: today.month, day: today.day)) else { return nil }
        return utc.dateComponents([.day], from: then, to: now).day
    }
}

/// The lint rule tables, kept word-for-word in step with validate.py.
enum Rules {
    static let forbiddenTerms: [String] = [
        #"\bcrack(ed|s)?\b"#, #"\bwarez\b"#, #"\brepack\b"#, #"\bkeygen\b"#, #"\bskidrow\b"#,
        #"\bcodex\b"#, #"\bfitgirl\b"#, #"\bdodi\b"#, #"\bempress\b"#,
        #"\bdenuvo[- ]?(bypass|removal|crack)\b"#,
        #"\bdrm[- ]?(free[- ]?patch|bypass|removal|strip)\b"#,
        #"\banti[- ]?cheat[- ]?(bypass|disable|defeat|patch)\b"#,
        #"\beac[- ]?bypass\b"#, #"\bbattleye[- ]?bypass\b"#, #"\bsteam[_ ]?emu\b"#,
        #"\bsteamless\b"#, #"\bgoldberg[- ]?emulator\b"#, #"\bcreamapi\b"#,
        #"\bsmartsteamemu\b"#, #"\bpirat(e|ed|ing|ebay)\b"#, #"\btorrent\b"#,
        #"\bnosteam\b"#, #"\bunlocker\b"#,
    ]

    static let forbiddenURLHosts: [String] = [
        "1337x", "rutracker", "thepiratebay", "rarbg", "nyaa",
        "megaup", "gofile.io", "anonfiles", "pixeldrain", "mediafire",
        "mega.nz", "zippyshare", "krakenfiles", "buzzheavier",
    ]

    static let privacyPatterns: [(NSRegularExpression, String)] = [
        (regex(#"\b7656119\d{10}\b"#), "Steam ID64 (see export must never emit LastOwner)"),
        (regex(#"/Users/(?!<)[^/\s"']+"#), "absolute macOS home path with a real username"),
        (regex(#"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#), "email address"),
        (regex(#"\bC:[\\/]+Users[\\/]+(?!(?:Public|Default|crossover)\b|<|\$)[^\\/\s"']+"#, caseInsensitive: true),
         "Windows user profile path with a real username"),
        (regex(#"drive_c[\\/]+users[\\/]+(?!(?:Public|Default|crossover)\b|<|\$)[^\\/\s"']+"#, caseInsensitive: true),
         "Wine prefix user folder with a real username"),
    ]

    static let knownVariables: Set<String> = [
        "GAME_DIR", "PREFIX", "DRIVE_C", "BOTTLE", "PROGRAM_FILES",
        "PROGRAM_FILES_X86", "PROGRAM_DATA", "APP_DATA", "TEMP",
    ]

    static let unimplementableBackends: [String: String] = [
        "winecx": "Gcenx/winecx returned 404 on 2026-09-03 and the wine-crossover cask was removed; there is no download source, so apply must refuse it",
    ]

    /// Verified from the DLLs CrossOver 26.3.0 ships; see validate.py for why
    /// wined3d is not in the set.
    static let noD3D12Stacks: Set<String> = ["dxmt", "dxvk"]

    private static let variablePattern = regex(#"\$(?:\{(\w+)\}|(\w+))"#)

    static func variables(in string: String) -> [String] {
        variablePattern.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { m in
            for group in 1...2 {
                if let r = Range(m.range(at: group), in: string) { return String(string[r]) }
            }
            return nil
        }
    }

    static func firstMatch(_ pattern: String, in string: String) -> String? {
        firstMatch(regex(pattern), in: string)
    }

    static func firstMatch(_ regex: NSRegularExpression, in string: String) -> String? {
        guard let m = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              let r = Range(m.range, in: string) else { return nil }
        return String(string[r])
    }

    private static func regex(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // Patterns are literals in this file; a bad one is a programming error.
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }
}
