import AppKit
import Darwin
import UniformTypeIdentifiers

enum FileActions {
    /// The records that are still on disk. Says so when some have gone, and takes those off the list.
    static func present(_ records: [FileRecord]) -> [FileRecord] {
        let gone = records.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard !gone.isEmpty else { return records }
        AppController.shared.searchModel.remove(gone.map(\.path))
        AppController.shared.index.rescan(force: true)
        tell(gone.count == 1 ? "“\(gone[0].name)” can't be found" : "\(gone.count) files can't be found",
             "They were moved or deleted, or their drive isn't connected.")
        let lost = Set(gone.map(\.path))
        return records.filter { !lost.contains($0.path) }
    }

    private static func tell(_ title: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    static func open(_ wanted: [FileRecord]) {
        let records = present(wanted)
        // Return on a "select all" would otherwise launch hundreds of apps and freeze the Mac.
        if records.count > 10 {
            let alert = NSAlert()
            alert.messageText = "Open \(records.count) files?"
            alert.addButton(withTitle: "Open All")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for record in records { NSWorkspace.shared.open(record.url) }
        NotificationCenter.default.post(name: .originFound, object: nil)
    }

    static func reveal(_ wanted: [FileRecord]) {
        let records = present(wanted)
        guard !records.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(records.map(\.url))
        NotificationCenter.default.post(name: .originFound, object: nil)
    }

    static func openSource(_ record: FileRecord) {
        guard let url = record.source.openableURL else { return }
        NSWorkspace.shared.open(url)
    }

    static func copySource(_ record: FileRecord) {
        let text = record.source.openableURL?.absoluteString ?? record.source.site
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func copyPath(_ record: FileRecord) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.path, forType: .string)
    }

    // MARK: Removing the origin

    private static let attributeName = "com.apple.metadata:kMDItemWhereFroms"

    /// Asks first, then deletes only the "where from" note. The file itself and the
    /// download warning macOS shows for new apps are left alone.
    @discardableResult
    static func confirmAndRemoveOrigin(_ records: [FileRecord]) -> Int {
        guard !records.isEmpty else { return 0 }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = records.count == 1
            ? "Remove the origin of “\(records[0].name)”?"
            : "Remove the origin of \(records.count) files?"
        alert.informativeText = "Before you send a file to someone, this erases the note saying which website or sender it came from. "
            + "The file itself isn't changed, and you won't be able to find it by origin afterwards."
        alert.addButton(withTitle: "Remove Origin")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return 0 }

        var removed = 0
        for record in records {
            if removexattr(record.path, attributeName, 0) == 0 { removed += 1 }
        }
        if removed < records.count {
            let note = NSAlert()
            note.messageText = "Some origins weren’t removed"
            note.informativeText = "Not changed: \(records.count - removed). The file may be locked or have no recorded origin."
            note.runModal()
        }
        if removed > 0 { AppController.shared.index.rescan(force: true) }
        return removed
    }
}

extension FileActions {
    static func copyFiles(_ wanted: [FileRecord]) {
        let records = present(wanted)
        guard !records.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(records.map { $0.url as NSURL })
    }

    static func rename(_ record: FileRecord) {
        guard !present([record]).isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Rename \(record.name)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = record.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != record.name else { return }
        // A slash would turn a rename into a move, Finder shows a colon as a slash, and a leading dot hides the file.
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix("."), name.utf8.count <= 255 else {
            tell("That name can't be used", "Leave out / and :, don't start with a dot, and keep it under 255 bytes.")
            return
        }
        relocate([(record, record.url.deletingLastPathComponent().appendingPathComponent(name))])
    }

    static func move(_ wanted: [FileRecord]) {
        let records = present(wanted)
        guard !records.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Move Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        relocate(records.map { ($0, folder.appendingPathComponent($0.name)) })
    }

    /// Never replaces a file: moveItem fails if the name is taken. The origin travels with the file.
    private static func relocate(_ moves: [(FileRecord, URL)]) {
        var done: [String] = []
        var failed: [String] = []
        for (record, target) in moves {
            // Already in that folder.
            if target.standardizedFileURL.path == record.url.standardizedFileURL.path { continue }
            do {
                if sameFile(record.path, target.path) {
                    // Only the capitals differ, which moveItem refuses as "already exists".
                    guard Darwin.rename(record.path, target.path) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                } else {
                    try FileManager.default.moveItem(at: record.url, to: target)
                }
                done.append(record.path)
            } catch { failed.append("\(record.name): \(error.localizedDescription)") }
        }
        if !done.isEmpty {
            AppController.shared.searchModel.remove(done)
            AppController.shared.index.rescan(force: true)
        }
        if !failed.isEmpty {
            tell(failed.count == 1 ? "A file wasn't moved" : "\(failed.count) files weren't moved",
                 failed.prefix(8).joined(separator: "\n"))
        }
    }

    private static func sameFile(_ a: String, _ b: String) -> Bool {
        guard a.lowercased() == b.lowercased() else { return false }
        func number(_ path: String) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? Int
        }
        return number(a) != nil && number(a) == number(b)
    }

    static func export(_ records: [FileRecord]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Origin results.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A leading quote stops spreadsheets from running a file name or link as a formula.
        func cell(_ text: String) -> String {
            let safe = text.first.map { "=+-@".contains($0) } == true ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let rows = records.map { r in
            [r.name, r.source.site, r.source.openableURL?.absoluteString ?? "", r.path, String(r.size),
             r.added == .distantPast ? "" : r.added.ISO8601Format()].map(cell).joined(separator: ",")
        }
        let text = (["Name,Source,Link,Path,Bytes,Added"] + rows).joined(separator: "\r\n")
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { NSAlert(error: error).runModal() }
    }

    static func airDrop(_ wanted: [FileRecord]) {
        let records = present(wanted)
        guard !records.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: records.map(\.url))
    }

    /// Writes "name.zip" beside the file and never replaces an existing one.
    static func compress(_ record: FileRecord) {
        guard !present([record]).isEmpty else { return }
        var target = record.url.appendingPathExtension("zip")
        if FileManager.default.fileExists(atPath: target.path) {
            target = record.url.appendingPathExtension("\(Int(Date().timeIntervalSince1970)).zip")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-c", "-k", "--keepParent", record.path, target.path]
        task.terminationHandler = { done in
            DispatchQueue.main.async {
                if done.terminationStatus == 0 { reveal_(target); return }
                try? FileManager.default.removeItem(at: target)  // Half a zip is worse than none.
                tell("The file wasn't compressed", "Check that the disk has room and the folder can be written to.")
            }
        }
        do { try task.run() }
        catch { tell("The file wasn't compressed", error.localizedDescription) }
    }

    private static func reveal_(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    static func trash(_ wanted: [FileRecord]) {
        let records = present(wanted)
        guard !records.isEmpty else { return }
        NSWorkspace.shared.recycle(records.map(\.url)) { moved, error in
            let paths = moved.keys.map(\.path)
            DispatchQueue.main.async {
                AppController.shared.searchModel.remove(paths)
                AppController.shared.index.rescan(force: true)
                if let error, moved.count < records.count {
                    tell("Not everything went to the Trash", error.localizedDescription)
                }
            }
        }
    }
}

/// How often each quick-search result gets opened. Older opens count for less (half after two weeks).
enum Usage {
    private static let key = "quickUsage"
    private static var table = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]] ?? [:]

    static func score(_ id: String) -> Double {
        guard let v = table[id], v.count == 2 else { return 0 }
        return v[0] * pow(0.5, (Date().timeIntervalSince1970 - v[1]) / 1_209_600)
    }

    static func note(_ id: String) {
        table[id] = [score(id) + 1, Date().timeIntervalSince1970]
        if table.count > 500, let weakest = table.keys.min(by: { score($0) < score($1) }) { table[weakest] = nil }
        UserDefaults.standard.set(table, forKey: key)
    }
}
