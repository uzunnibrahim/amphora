import Foundation

/// Where Amphora keeps what it installs. `AMPHORA_HOME` relocates all of it,
/// which tests use so they never touch the real Library folders.
public enum AmphoraPaths {
    private static var home: URL? {
        ProcessInfo.processInfo.environment["AMPHORA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    public static var support: URL {
        home ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Amphora")
    }

    public static var engines: URL { support.appendingPathComponent("Engines") }
    public static var bottles: URL { support.appendingPathComponent("Bottles") }
    /// Recipes written here by `amphora export`, kept apart from the ones a
    /// build ships with.
    public static var recipes: URL { support.appendingPathComponent("Recipes") }

    /// Store art and other things that can always be fetched again.
    public static var artwork: URL {
        (home?.appendingPathComponent("Artwork"))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/Amphora/Artwork")
    }

    public static var downloads: URL {
        (home?.appendingPathComponent("Downloads"))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/Amphora/Downloads")
    }
}
