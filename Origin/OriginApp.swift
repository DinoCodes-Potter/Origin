import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppController.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Indexer.shared.quit()
        Assistant.shared.stop()
        Embedder.shared.stop()
    }

    /// With no Dock icon, opening the app again from Finder or Spotlight is how people find it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppController.shared.showSearch()
        return false  // Handled here; AppKit must not also reopen.
    }
}

@main
struct OriginApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(index: AppController.shared.index)
        } label: {
            Image(systemName: "arrow.down.doc")
        }
        .menuBarExtraStyle(.menu)
    }
}
