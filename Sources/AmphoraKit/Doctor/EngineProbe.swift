import Foundation

/// A graphics stack an engine install carries, and how we know.
public struct GraphicsComponent: Sendable {
    public let stack: String
    /// nil when presence cannot be checked because the file location inside
    /// that engine has not been verified.
    public let present: Bool?
    public let evidence: String
}

public struct EngineInstall: Sendable {
    public let name: String
    /// The value a recipe's `requires.engine.backend` uses.
    public let backend: String
    public let appURL: URL
    public let bundleVersion: String?
    /// Version conditions are evaluated against. For CrossOver this is the
    /// `Public Version` from `wine --version`, e.g. 26.3.0.
    public let engineVersion: String?
    public let wineBinary: URL?
    public let graphics: [GraphicsComponent]
    /// A beta build, or one carrying an experimental layer. Listed only when
    /// asked for; everything else treats it like any other engine.
    public var isPreview = false
}

public enum EngineProbe {
    /// Install locations, all verified: CrossOver paths from the machine and
    /// from the Anno 117 installer's search order; Homebrew cask app names
    /// from `brew info --cask --json=v2`.
    public static func probe(applications: URL = URL(fileURLWithPath: "/Applications"),
                             runVersionCommand: Bool = true,
                             amphoraEngines: URL = AmphoraPaths.engines) -> [EngineInstall] {
        var found: [EngineInstall] = []
        let fm = FileManager.default

        for (name, bundle) in [("CrossOver Preview", "CrossOver Preview.app"), ("CrossOver", "CrossOver.app")] {
            let app = applications.appendingPathComponent(bundle)
            guard fm.fileExists(atPath: app.path) else { continue }
            let root = app.appendingPathComponent("Contents/SharedSupport/CrossOver")
            let wine = root.appendingPathComponent("bin/wine")
            let hasWine = fm.isExecutableFile(atPath: wine.path)

            var version: String?
            if hasWine, runVersionCommand, let out = Shell.run(wine.path, ["--version"])?.output {
                version = parseCrossOverVersion(out)
            }

            let d3dmetal = "lib64/apple_gptk/external/libd3dshared.dylib"
            let dxmt = "lib/dxmt"
            found.append(EngineInstall(
                name: name, backend: "crossover", appURL: app,
                bundleVersion: bundleVersion(app),
                engineVersion: version,
                wineBinary: hasWine ? wine : nil,
                graphics: [
                    GraphicsComponent(stack: "d3dmetal", present: fm.fileExists(atPath: root.appendingPathComponent(d3dmetal).path), evidence: d3dmetal),
                    GraphicsComponent(stack: "dxmt", present: fm.fileExists(atPath: root.appendingPathComponent(dxmt).path), evidence: dxmt),
                    GraphicsComponent(stack: "wined3d", present: hasWine, evidence: "Wine's own renderer"),
                    // CrossOver 26.3.0 ships DXVK in lib/dxvk over its bundled
                    // lib64/libMoltenVK.dylib; cxcompatdb.so searches that path.
                    GraphicsComponent(stack: "dxvk", present: fm.fileExists(atPath: root.appendingPathComponent("lib/dxvk").path), evidence: "lib/dxvk over bundled MoltenVK"),
                ]
            ))
        }

        let gptk = applications.appendingPathComponent("Game Porting Toolkit.app")
        if fm.fileExists(atPath: gptk.path) {
            let wine = gptk.appendingPathComponent("Contents/Resources/wine/bin/wine64")
            found.append(EngineInstall(
                name: "Game Porting Toolkit", backend: "gptk", appURL: gptk,
                bundleVersion: bundleVersion(gptk), engineVersion: bundleVersion(gptk),
                wineBinary: fm.isExecutableFile(atPath: wine.path) ? wine : nil,
                graphics: [GraphicsComponent(stack: "d3dmetal", present: nil, evidence: "location inside GPTK not verified")]
            ))
        }

        for (name, backend) in [("Wine Stable", "wine-stable"), ("Wine Staging", "wine-staging"), ("Wine Devel", "wine-devel")] {
            let app = applications.appendingPathComponent("\(name).app")
            guard fm.fileExists(atPath: app.path) else { continue }
            let wine = ["Contents/Resources/wine/bin/wine", "Contents/Resources/wine/bin/wine64"]
                .map { app.appendingPathComponent($0) }
                .first { fm.isExecutableFile(atPath: $0.path) }
            found.append(EngineInstall(
                name: name, backend: backend, appURL: app,
                bundleVersion: bundleVersion(app), engineVersion: bundleVersion(app),
                wineBinary: wine,
                graphics: [GraphicsComponent(stack: "wined3d", present: wine != nil, evidence: "Wine's own renderer")]
            ))
        }
        // Engines Amphora downloaded itself. Their receipts record exactly what
        // was installed, so there is nothing to guess about version or layout.
        let names = ["wine-staging": "Wine Staging", "wine-devel": "Wine Devel", "wine-stable": "Wine Stable", "whiskywine": "Whisky Wine"]
        for (receipt, directory) in EngineReceipt.installed(root: amphoraEngines) {
            let wine = directory.appendingPathComponent(receipt.wineBinary)
            let present = fm.isExecutableFile(atPath: wine.path)
            // Both layouts keep lib/ beside bin/, so DXMT's unix side is found the same way.
            let unixLib = wine.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/wine/x86_64-unix")
            let dxmt = fm.fileExists(atPath: unixLib.appendingPathComponent("winemetal.so").path)
            let dxvk = fm.fileExists(atPath: directory.appendingPathComponent("Libraries/DXVK/x64/d3d11.dll").path)
            // The layer, if any, is in the name: two installs of the same Wine
            // version are otherwise one line printed twice.
            let layered = receipt.layerLabel.map { " + \($0)" } ?? ""
            found.append(EngineInstall(
                name: "\(names[receipt.backend] ?? receipt.backend) \(receipt.version)\(layered) (Amphora)",
                backend: receipt.backend, appURL: directory,
                bundleVersion: nil, engineVersion: receipt.version,
                wineBinary: present ? wine : nil,
                graphics: [
                    GraphicsComponent(stack: "wined3d", present: present, evidence: "Wine's own renderer"),
                    GraphicsComponent(stack: "dxmt", present: dxmt, evidence: "lib/wine/x86_64-unix/winemetal.so"),
                    GraphicsComponent(stack: "dxvk", present: dxvk, evidence: "Libraries/DXVK"),
                ],
                isPreview: receipt.isPreview
            ))
        }
        return found
    }

    /// Extracts `26.3.0` from CrossOver's `wine --version` output.
    public static func parseCrossOverVersion(_ output: String) -> String? {
        for line in output.split(separator: "\n") where line.hasPrefix("Public Version:") {
            let v = line.dropFirst("Public Version:".count).trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? nil : v
        }
        return nil
    }

    private static func bundleVersion(_ app: URL) -> String? {
        Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String
    }
}
