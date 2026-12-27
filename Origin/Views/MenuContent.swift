import AppKit
import SwiftUI

struct MenuContent: View {
    @ObservedObject var index: SourceIndex
    @AppStorage("openShortcut") private var openStored = ""

    var body: some View {
        Button(openStored.isEmpty ? "Find a File…  ⌃⌥O" : "Find a File…  \(Shortcut.open.label)") { AppController.shared.showSearch() }

        let recent = Array(index.records.prefix(8))
        Menu("Latest Downloads") {
            if recent.isEmpty {
                Text(index.isGathering ? "Looking…" : "Nothing yet")
            } else {
                ForEach(recent) { record in
                    Button("\(record.name)  ·  \(record.source.site)") {
                        FileActions.reveal([record])
                    }
                }
            }
        }

        Button("Ask Your Files…") { AskWindow.show() }

        Menu("Tools") {
            Button("Organize a Folder…") { VaultActions.showOrganizer() }
            Button("Duplicate Cleaner…") { VaultActions.showCleaner() }
            Button("Private Vault…") { VaultActions.showVault() }
        }

        Divider()

        if Indexer.on {
            Button("Check for New Files") {
                Indexer.shared.checkForNew()
                NameIndex.shared.refresh(force: true)
            }
            Button(Indexer.userPaused ? "Resume Indexing" : "Pause Indexing") {
                Indexer.shared.setPaused(!Indexer.userPaused)
            }
        }

        Button("Settings…") { AppController.shared.showSettings() }
            .keyboardShortcut(",")
        Button("Check for Updates…") { Task { @MainActor in Updater.shared.check(asked: true) } }
        Button("Quit Origin") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
