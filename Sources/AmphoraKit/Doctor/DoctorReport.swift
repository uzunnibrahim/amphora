import Foundation

public enum AmphoraVersion {
    public static let current = "0.1.0-dev"
}

public struct DoctorReport: Sendable {
    public enum Status: String, Sendable {
        case ok, warning, missing, unknown
    }

    public struct Check: Sendable {
        public let title: String
        public let status: Status
        public let detail: String
        public let fix: String?

        init(_ title: String, _ status: Status, _ detail: String, fix: String? = nil) {
            self.title = title
            self.status = status
            self.detail = detail
            self.fix = fix
        }
    }

    public struct RecipeFit: Sendable {
        public let id: String
        public let gameName: String
        public let checks: [Check]
        public let unverifiedCount: Int
    }

    public let generatedAt: Date
    public let system: SystemInfo
    public let engines: [EngineInstall]
    public let bottles: [Bottle]
    public let checks: [Check]
    public let recipes: [RecipeFit]
    /// Recipes left out because they do not verify; checking a machine against
    /// a malformed recipe would produce confident nonsense.
    public let skippedRecipes: [(file: String, errors: Int)]

    /// Problems that stop every game, as opposed to one recipe's gaps.
    public var hasBlockingProblem: Bool {
        checks.contains { $0.status == .missing }
    }

    /// `showBetas` changes the engine list only. Recipes and bottles are still
    /// measured against every engine on the machine: a bottle made with a beta
    /// must not read as one whose engine is gone.
    public static func build(system: SystemInfo, engines: [EngineInstall], bottles: [Bottle],
                             recipeFiles: [URL], verifier: RecipeVerifier = RecipeVerifier(),
                             showBetas: Bool = false, now: Date = Date()) -> DoctorReport {
        var checks: [Check] = []

        checks.append(system.isAppleSilicon
            ? Check("Apple Silicon", .ok, system.cpuBrand ?? "arm64")
            : Check("Apple Silicon", .missing, "not an Apple Silicon Mac", fix: "Amphora targets Apple Silicon Macs only."))
        if system.runningTranslated {
            checks.append(Check("Native execution", .warning, "amphora itself runs under Rosetta, so these readings describe the translated environment", fix: "Use the arm64 build."))
        }
        checks.append(Check("macOS", .ok, system.macOSVersion))

        if !system.rosettaInstalled {
            checks.append(Check("Rosetta 2", .missing, "not installed; every x86 Windows game needs it", fix: "softwareupdate --install-rosetta --agree-to-license"))
        } else {
            checks.append(Check("Rosetta 2", .ok, system.rosettaDaemonRunning ? "installed, oahd running" : "installed (oahd not running at this moment)"))
        }

        if engines.isEmpty {
            checks.append(Check("Wine engine", .missing, "no engine found: none installed by Amphora, and no CrossOver, Game Porting Toolkit or Homebrew Wine in /Applications",
                                fix: "`amphora engines install wine-staging`. D3D12 games also need Game Porting Toolkit, which you install yourself: `amphora engines list` explains why."))
        } else {
            let listed = showBetas ? engines : engines.filter { !$0.isBeta }
            for e in listed {
                let version = e.engineVersion ?? e.bundleVersion ?? "version unknown"
                if e.wineBinary == nil {
                    checks.append(Check(e.name, .warning, "\(version), but its wine binary was not found where expected"))
                } else {
                    checks.append(Check(e.name, .ok, "\(version), backend `\(e.backend)`"))
                }
            }
            let hidden = engines.count - listed.count
            if hidden > 0 {
                checks.append(Check("Beta engines", .ok, "\(hidden) installed, not listed here"))
            }
        }

        if let free = system.freeDiskBytes {
            checks.append(Check("Free disk", .ok, gib(free) + " available on the home volume"))
        } else {
            checks.append(Check("Free disk", .unknown, "could not read volume capacity"))
        }
        checks.append(Check("Bottles", bottles.isEmpty ? .warning : .ok,
                            bottles.isEmpty ? "none found; create one with `amphora bottles create <name>`"
                                : "\(bottles.count): " + bottles.map { $0.kind == .amphora ? "\($0.name) (Amphora)" : "\($0.name) (CrossOver)" }.joined(separator: ", ")))

        var fits: [RecipeFit] = []
        var skipped: [(file: String, errors: Int)] = []
        for url in recipeFiles {
            let report = verifier.verify(fileAt: url)
            guard report.errors.isEmpty, let doc = try? YAMLLoader.load(contentsOf: url) else {
                skipped.append((url.lastPathComponent, max(report.errors.count, 1)))
                continue
            }
            fits.append(fit(doc, system: system, engines: engines, bottles: bottles))
        }

        return DoctorReport(generatedAt: now, system: system, engines: engines, bottles: bottles,
                            checks: checks, recipes: fits, skippedRecipes: skipped)
    }

    // MARK: - Recipe fit

    static func fit(_ doc: JSONValue, system: SystemInfo, engines: [EngineInstall], bottles: [Bottle]) -> RecipeFit {
        var checks: [Check] = []
        let id = doc["id"]?.string ?? "?"
        let stores = doc["game"]?["stores"]?.array ?? []
        let appids = Set(stores.compactMap { $0["steam_appid"]?.number.map { Int($0) } })
        let epicNames = Set(stores.compactMap { $0["epic_app_name"]?.string })
        let unverified = Set((doc["unverified"]?.array ?? []).compactMap { $0["path"]?.string })
        let requires = doc["requires"]

        let placements: [(bottle: Bottle, game: InstalledGame)] = bottles.flatMap { b in
            b.games.filter { g in
                (g.steamAppID.map(appids.contains) ?? false) || (g.epicAppName.map(epicNames.contains) ?? false)
            }.map { (b, $0) }
        }

        if placements.isEmpty {
            let storeNames = stores.compactMap { $0["store"]?.string }.joined(separator: ", ")
            var detail = "not found in any bottle (stores: \(storeNames))"
            var status = Status.warning
            if let needGiB = requires?["disk_gb"]?.number, let free = system.freeDiskBytes {
                detail += "; needs \(Int(needGiB)) GiB, \(gib(free)) free"
                if Double(free) / 1_073_741_824 < needGiB { status = .missing }
            }
            checks.append(Check("Game installed", status, detail))
        }
        for p in placements {
            var detail = "bottle \"\(p.bottle.name)\" via \(p.game.store.rawValue)"
            if let size = p.game.sizeBytes { detail += ", \(gib(size))" }
            if p.game.downloadIncomplete { detail += " -- download incomplete" }
            checks.append(Check("Game installed", p.game.downloadIncomplete ? .warning : .ok, detail))
        }
        // What a bottle holds is only the recipe's if apply put it there.
        for p in placements where p.bottle.kind == .amphora {
            let applied = RecipeLibrary.applied(in: p.bottle).contains(id)
            checks.append(Check("Recipe applied", applied ? .ok : .warning,
                                applied ? "bottle \"\(p.bottle.name)\" has this recipe applied"
                                        : "bottle \"\(p.bottle.name)\" has not had this recipe applied",
                                fix: applied ? nil : "amphora apply \(id) --bottle \"\(p.bottle.name)\""))
        }

        let backend = requires?["engine"]?["backend"]?.string ?? "?"
        // The engine of the bottle the game is actually in. With two whiskywine
        // engines installed, "any whiskywine" is the wrong one to report on.
        let engine = placements.compactMap { placement in
            engines.first { $0.appURL.lastPathComponent == placement.bottle.engineID }
        }.first { $0.backend == backend } ?? engines.first { $0.backend == backend }
        if let e = engine {
            var status = Status.ok
            var detail = "\(e.name) \(e.engineVersion ?? e.bundleVersion ?? "version unknown")"
            for (key, wrongOrder, word) in [("min_version", ComparisonResult.orderedAscending, "at least"), ("max_version", .orderedDescending, "at most")] {
                guard let bound = requires?["engine"]?[key]?.string, bound != "UNVERIFIED" else { continue }
                if let v = e.engineVersion {
                    if Version.compare(v, bound) == wrongOrder { status = .missing; detail += "; recipe needs \(word) \(bound)" }
                } else {
                    status = .unknown; detail += "; cannot compare with \(word) \(bound)"
                }
            }
            checks.append(Check("Engine `\(backend)`", status, detail))
        } else {
            // Amphora installs its own engines, so nothing here asks for a package
            // manager except the one archive Amphora may not distribute.
            let fixes = [
                "crossover": "Install CrossOver from codeweavers.com.",
                "gptk": "Game Porting Toolkit carries Apple's D3DMetal, which Amphora may not distribute, so you install it yourself: brew install --cask gcenx/wine/game-porting-toolkit",
                "whiskywine": "`amphora engines install whiskywine`, or the Engines & Bottles screen in the app.",
                "wine-staging": "`amphora engines install wine-staging`, or the Engines & Bottles screen in the app.",
                "wine-devel": "`amphora engines install wine-devel`, or the Engines & Bottles screen in the app.",
                "wine-stable": "Not in Amphora's engine catalogue yet.",
                "winecx": "Nothing to install: Gcenx/winecx has returned 404 since 2026-09-03.",
            ]
            checks.append(Check("Engine `\(backend)`", .missing, "not installed", fix: fixes[backend]))
        }

        let stackValue = requires?["graphics"]?["stack"]
        let stacks = stackValue?.array?.compactMap(\.string) ?? [stackValue?.string].compactMap { $0 }
        var chosenStack: String?
        if let e = engine {
            let states = stacks.map { s in (s, e.graphics.first { $0.stack == s }.map { $0.present } ?? false) }
            chosenStack = states.first { $0.1 == true }?.0
            let words = states.map { "\($0.0) \($0.1 == true ? "present" : $0.1 == false ? "absent" : "unchecked")" }
            let status: Status = chosenStack != nil ? .ok : (states.contains { $0.1 == nil } ? .unknown : .missing)
            let doubt = unverified.contains("requires.graphics.stack") ? " -- the recipe's stack list is itself unverified" : ""
            checks.append(Check("Graphics stack", status, words.joined(separator: ", ") + (chosenStack.map { "; would use \($0)" } ?? "") + doubt))
        } else {
            checks.append(Check("Graphics stack", .unknown, "no `\(backend)` engine to inspect"))
        }

        if backend == "crossover" {
            for p in placements {
                if let forced = p.bottle.graphicsBackend {
                    let fits = stacks.contains(forced)
                    checks.append(Check("Bottle graphics backend", fits ? .ok : .warning,
                                        "bottle \"\(p.bottle.name)\" forces \(forced)" + (fits ? "" : ", but the recipe needs \(stacks.joined(separator: " or "))"),
                                        fix: fits ? nil : "Set CX_GRAPHICS_BACKEND to \(stacks.first ?? "?") in the bottle's [EnvironmentVariables], or pick it in CrossOver's bottle settings."))
                } else {
                    checks.append(Check("Bottle graphics backend", .unknown,
                                        "bottle \"\(p.bottle.name)\" does not set CX_GRAPHICS_BACKEND, so CrossOver's Auto mode decides at launch (observed choosing d3dmetal on CrossOver 26.3.0; not guaranteed elsewhere)"))
                }
            }
        }

        if requires?["rosetta2"]?.bool ?? true {
            checks.append(Check("Rosetta 2", system.rosettaInstalled ? .ok : .missing, system.rosettaInstalled ? "installed" : "required by this recipe"))
        }

        if let min = requires?["macos"]?["min"]?.string {
            if min == "UNVERIFIED" {
                checks.append(Check("macOS floor", .unknown, "recipe's minimum macOS is unverified; this Mac runs \(system.macOSVersion)"))
            } else {
                let ok = Version.compare(system.macOSVersion, min) != .orderedAscending
                checks.append(Check("macOS floor", ok ? .ok : .missing, "needs \(min), this Mac runs \(system.macOSVersion)"))
            }
        }

        if let wanted = doc["prefix"]?["windows_version"]?.string {
            let note = unverified.contains("prefix.windows_version") ? " (recipe value is unverified)" : ""
            for p in placements {
                let template = p.bottle.template ?? "unknown"
                let matches = template == wanted || template.hasPrefix(wanted + "_")
                checks.append(Check("Windows version", matches ? .ok : .warning,
                                    "bottle \"\(p.bottle.name)\" uses \(template), recipe asks for \(wanted)\(note)"))
            }
        }

        let context = Condition.Context(engineVersion: engine?.engineVersion, engineBackend: engine?.backend,
                                        graphicsStack: chosenStack, macosVersion: system.macOSVersion, chip: system.chip)
        func condition(_ title: String, _ text: String, path: String) {
            guard let c = try? Condition(text) else {
                checks.append(Check(title, .missing, "condition `\(text)` does not parse"))
                return
            }
            let doubt = unverified.contains(path)
            let note = doubt ? " -- and this condition is itself unverified" : ""
            switch c.evaluate(in: context) {
            case .some(true): checks.append(Check(title, .ok, "`\(text)` holds here, so it applies\(note)"))
            case .some(false): checks.append(Check(title, doubt ? .warning : .ok, "`\(text)` is false here, so it is skipped\(note)"))
            case .none: checks.append(Check(title, .unknown, "`\(text)` cannot be evaluated on this machine\(note)"))
            }
        }
        for (i, group) in (doc["prefix"]?["dll_overrides"]?.array ?? []).enumerated() {
            if let text = group["condition"]?.string {
                condition("DLL overrides `\(group["scope"]?.string ?? "?")`", text, path: "prefix.dll_overrides[\(i)].condition")
            }
        }
        for (i, artifact) in (doc["artifacts"]?.array ?? []).enumerated() {
            if let text = artifact["condition"]?.string {
                condition("Artifact `\(artifact["id"]?.string ?? "#\(i)")`", text, path: "artifacts[\(i)].condition")
            }
        }

        return RecipeFit(id: id, gameName: doc["game"]?["name"]?.string ?? id, checks: checks,
                         unverifiedCount: doc["unverified"]?.array?.count ?? 0)
    }

    static func gib(_ bytes: Int64) -> String {
        String(format: "%.1f GiB", Double(bytes) / 1_073_741_824)
    }
}
