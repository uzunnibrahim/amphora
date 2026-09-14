import AmphoraKit
import AppKit
import SwiftUI

@main
struct AmphoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var monitor = MonitorModel()

    var body: some Scene {
        WindowGroup("Amphora") {
            ContentView(model: model, monitor: monitor)
                .frame(minWidth: 860, minHeight: 560)
        }
        .windowResizability(.contentMinSize)
    }
}

/// Run straight from `swift run` the binary has no bundle, so AppKit would
/// treat it as a background tool with no Dock icon or focus.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
