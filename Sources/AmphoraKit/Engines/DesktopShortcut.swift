import Foundation

/// A game on the Desktop: a small application bundle that runs one Amphora
/// command. It carries the game's own artwork as its icon, so the Desktop shows
/// the game rather than a generic stub.
///
/// The bundle holds no copy of Amphora. It looks Amphora up when it is opened,
/// first where it was when the shortcut was made and then by bundle identifier,
/// so moving Amphora does not break it. Deleting the shortcut changes nothing
/// else: no bottle, no game and no setting lives here.
public enum DesktopShortcut {
    public struct ShortcutError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public static var desktop: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
    }

    /// The identifier `build-app.sh` gives the dashboard, which is how a
    /// shortcut finds it again after it has been moved.
    public static let appBundleID = "com.uzunnibrahim.amphora"

    /// The CLI inside that bundle. Not "amphora": this filesystem does not tell
    /// that apart from the dashboard's own "Amphora", so the two would be one
    /// file.
    public static let cliName = "amphora-cli"

    /// The dashboard's bundle: the one this code is running inside when that is
    /// an app, else whatever Spotlight knows about. Recorded in a shortcut so
    /// the usual case needs no search at all.
    public static func installedApp(bundle: Bundle = .main) -> URL? {
        if bundle.bundleURL.pathExtension == "app",
           FileManager.default.isExecutableFile(
               atPath: bundle.bundleURL.appendingPathComponent("Contents/MacOS/\(cliName)").path) {
            return bundle.bundleURL
        }
        let fm = FileManager.default
        func usable(_ url: URL) -> Bool {
            fm.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/\(cliName)").path)
        }
        if let found = Shell.run("/usr/bin/mdfind",
                                 ["kMDItemCFBundleIdentifier == '\(appBundleID)'"])?.output
            .split(whereSeparator: \.isNewline).map({ URL(fileURLWithPath: String($0)) })
            .first(where: usable) {
            return found
        }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [URL(fileURLWithPath: "/Applications/Amphora.app"),
                home.appendingPathComponent("Applications/Amphora.app")].first(where: usable)
    }

    /// A name that is safe as a file name: the separators macOS reserves and
    /// line breaks, nothing else. Game titles carry colons often enough to
    /// matter.
    public static func fileName(for game: String) -> String {
        let cleaned = game
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: " -")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Game" : cleaned
    }

    /// Wraps a string for `sh`, which is the only quoting this needs: single
    /// quotes take everything literally, and an embedded quote closes, escapes
    /// and reopens.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// The prefix every shortcut's bundle identifier starts with, which is how
    /// one is told apart from an application that only shares its name.
    static let shortcutIDPrefix = appBundleID + ".shortcut."

    /// True when the bundle at `url` is a shortcut this code wrote.
    static func isShortcut(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String else { return false }
        return id.hasPrefix(shortcutIDPrefix)
    }

    /// Writes `<desktop>/<name>.app`, replacing a shortcut of the same name.
    /// An application of that name that is not a shortcut is left alone.
    ///
    /// - Parameters:
    ///   - arguments: the Amphora command, e.g. `["launch", "the-witcher-3", "--bottle", "Steam"]`.
    ///   - amphoraApp: the dashboard's bundle, recorded so the usual case needs no search.
    ///   - icon: an `.icns` to copy in. Without one the shortcut still works and looks generic.
    @discardableResult
    public static func make(name: String, arguments: [String], amphoraApp: URL?, icon: URL?,
                            desktop: URL = Self.desktop,
                            log: @Sendable (String) -> Void = { _ in }) throws -> URL {
        let fm = FileManager.default
        guard !arguments.isEmpty else { throw ShortcutError("a shortcut needs a command to run") }
        let safe = fileName(for: name)
        let bundle = desktop.appendingPathComponent("\(safe).app")
        if fm.fileExists(atPath: bundle.path) {
            // "Hades.app" on the Desktop may be the Mac game, not a shortcut.
            guard isShortcut(bundle) else {
                throw ShortcutError("\(ReportRenderer.tilde(bundle.path)) is already there and is not an Amphora shortcut; move or rename it first")
            }
            try fm.removeItem(at: bundle)
        }

        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        let resources = bundle.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        let recorded = amphoraApp.map { shellQuoted($0.path) } ?? "''"
        let command = arguments.map(shellQuoted).joined(separator: " ")
        let script = """
        #!/bin/sh
        # Made by Amphora for \(safe). Deleting this changes nothing else.
        app=\(recorded)
        name=\(shellQuoted(safe))
        # Where it was, then where Spotlight says it is, then where apps go.
        for candidate in "$app" \\
            "$(mdfind "kMDItemCFBundleIdentifier == '\(appBundleID)'" 2>/dev/null | head -1)" \\
            /Applications/Amphora.app "$HOME/Applications/Amphora.app"; do
            if [ -n "$candidate" ] && [ -x "$candidate/Contents/MacOS/\(cliName)" ]; then
                app=$candidate
                break
            fi
        done
        cli="$app/Contents/MacOS/\(cliName)"
        if [ ! -x "$cli" ]; then
            osascript -e 'display alert "Amphora was not found" message "This shortcut starts the game through Amphora. Open Amphora once, then try again."'
            exit 1
        fi
        logs="$HOME/Library/Logs/Amphora"
        mkdir -p "$logs"
        if ! "$cli" \(command) >>"$logs/$name.log" 2>&1; then
            osascript -e 'on run argv' \\
                -e 'display alert (item 1 of argv) & " did not start" message "Amphora wrote what happened to Library/Logs/Amphora."' \\
                -e 'end run' "$name"
            exit 1
        fi
        """
        let executable = macOS.appendingPathComponent(safe)
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        if let icon {
            try fm.copyItem(at: icon, to: resources.appendingPathComponent("icon.icns"))
        }
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleExecutable</key><string>\(escaped(safe))</string>
          <key>CFBundleIdentifier</key><string>\(shortcutIDPrefix)\(slug(safe))</string>
          <key>CFBundleName</key><string>\(escaped(safe))</string>
          <key>CFBundleDisplayName</key><string>\(escaped(safe))</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>CFBundleShortVersionString</key><string>1.0</string>
          <key>NSHighResolutionCapable</key><true/>\(icon == nil ? "" : "\n  <key>CFBundleIconFile</key><string>icon</string>")
        </dict>
        </plist>
        """
        try Data(plist.utf8).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        // Without this the Finder keeps showing whatever it cached for the path.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundle.path)
        log("shortcut \(ReportRenderer.tilde(bundle.path))")
        return bundle
    }

    public static func slug(_ name: String) -> String {
        let allowed = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(allowed).split(separator: "-").joined(separator: "-")
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
