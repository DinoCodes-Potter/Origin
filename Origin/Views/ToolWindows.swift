import AppKit
import CryptoKit
import Darwin
import SwiftUI
import Vision

/// One window per tool, made on demand.
enum ToolWindow {
    private static var windows: [String: NSWindow] = [:]

    static func show<V: View>(_ title: String, width: CGFloat, height: CGFloat, _ view: V) {
        let window: NSWindow
        if let existing = windows[title] {
            window = existing
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            window.center()
            windows[title] = window
        }
        window.contentView = NSHostingView(rootView: view.themedWindow())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func close(_ title: String) {
        windows[title]?.contentView = NSView()
        windows[title]?.close()
    }

    static func alert(_ title: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    static func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private func byteText(_ size: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
}

private func topFiles(_ folder: URL) -> [URL] {
    let keys: [URLResourceKey] = [.isRegularFileKey]
    let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                            options: [.skipsHiddenFiles])) ?? []
    return all.filter { (try? $0.resourceValues(forKeys: Set(keys)))?.isRegularFile == true }
}

private func chooseFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    return panel.runModal() == .OK ? panel.url : nil
}

// MARK: - Organizer

enum OrganizeRule: String, CaseIterable, Identifiable {
    case kind = "By type", month = "By month", source = "By website or sender"
    var id: String { rawValue }
}

struct PlannedMove: Identifiable, Codable {
    var id: String { from }
    let from: String
    let to: String
}

enum Organizer {
    private static var journal: URL { Library.folder.appendingPathComponent("organizer-undo.json") }

    private static func bucket(_ url: URL, rule: OrganizeRule, sources: [String: String]) -> String? {
        let ext = url.pathExtension.lowercased()
        switch rule {
        case .kind:
            if Extractor.images.contains(ext) { return "Images" }
            if Extractor.videos.contains(ext) { return "Videos" }
            if Extractor.sounds.contains(ext) { return "Audio" }
            if Category.documents.matches(ext) { return "Documents" }
            if Category.archives.matches(ext) { return "Archives and Installers" }
            return "Other"
        case .month:
            let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            guard let date = values?.addedToDirectoryDate ?? values?.creationDate else { return nil }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM"
            return format.string(from: date)
        case .source:
            // A sender's address can hold characters a folder name can't.
            return sources[url.path].map { $0.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        }
    }

    /// Only files directly in the folder move; subfolders are left as they are.
    static func plan(_ folder: URL, rule: OrganizeRule) -> [PlannedMove] {
        let sources = Dictionary(AppController.shared.index.records.map { ($0.path, $0.source.site) }, uniquingKeysWith: { a, _ in a })
        var taken = Set<String>()
        return topFiles(folder).compactMap { url -> PlannedMove? in
            if ["download", "crdownload", "part"].contains(url.pathExtension.lowercased()) { return nil }
            guard let name = bucket(url, rule: rule, sources: sources), !name.isEmpty, name != "..", name != "." else { return nil }
            var target = Vault.free(folder.appendingPathComponent(name).appendingPathComponent(url.lastPathComponent))
            while !taken.insert(target.path.lowercased()).inserted {
                target = target.deletingLastPathComponent().appendingPathComponent("copy of " + target.lastPathComponent)
            }
            return PlannedMove(from: url.path, to: target.path)
        }
        .sorted { $0.to < $1.to }
    }

    /// Records what really moved, so Undo can put exactly that back.
    static func apply(_ moves: [PlannedMove]) -> Int {
        let fm = FileManager.default
        var done: [PlannedMove] = []
        for move in moves {
            let target = URL(fileURLWithPath: move.to)
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(atPath: move.from, toPath: move.to)) != nil { done.append(move) }
        }
        if !done.isEmpty {
            try? fm.createDirectory(at: Library.folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(done).write(to: journal, options: .atomic)
        }
        AppController.shared.index.rescan(force: true)
        return done.count
    }

    static var canUndo: Bool { FileManager.default.fileExists(atPath: journal.path) }

    static func undo() -> Int {
        guard let data = try? Data(contentsOf: journal),
              let moves = try? JSONDecoder().decode([PlannedMove].self, from: data) else { return 0 }
        let fm = FileManager.default
        var back = 0
        var left: [PlannedMove] = []
        for move in moves {
            if (try? fm.moveItem(atPath: move.to, toPath: move.from)) != nil {
                back += 1
                // Remove a folder the organizer made, but only once it is empty.
                let parent = (move.to as NSString).deletingLastPathComponent
                if (try? fm.contentsOfDirectory(atPath: parent))?.filter({ $0 != ".DS_Store" }).isEmpty == true {
                    try? fm.removeItem(atPath: parent)
                }
            } else {
                left.append(move)
            }
        }
        if left.isEmpty { try? fm.removeItem(at: journal) }
        else { try? JSONEncoder().encode(left).write(to: journal, options: .atomic) }
        AppController.shared.index.rescan(force: true)
        return back
    }
}

private final class OrganizerState: ObservableObject {
    @Published var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    @Published var rule = OrganizeRule.kind { didSet { refresh() } }
    @Published var moves: [PlannedMove] = []
    @Published var skipped: Set<String> = []
    @Published var canUndo = Organizer.canUndo

    func refresh() {
        skipped = []
        moves = Organizer.plan(folder, rule: rule)
        canUndo = Organizer.canUndo
    }
}

struct OrganizerView: View {
    @StateObject private var state = OrganizerState()

    var body: some View {
        let chosen = state.moves.filter { !state.skipped.contains($0.id) }
        VStack(alignment: .leading, spacing: Metric.gap) {
            HStack {
                Button("Folder: \(state.folder.lastPathComponent)…") {
                    if let picked = chooseFolder() { state.folder = picked; state.refresh() }
                }
                Picker("Sort", selection: $state.rule) {
                    ForEach(OrganizeRule.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Spacer()
            }
            Text("Nothing moves until you press Move. Untick anything you want to stay.")
                .font(.caption).foregroundStyle(.secondary)
            List(state.moves) { move in
                Toggle(isOn: Binding(get: { !state.skipped.contains(move.id) },
                                     set: { if $0 { state.skipped.remove(move.id) } else { state.skipped.insert(move.id) } })) {
                    HStack {
                        Text((move.from as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                        Text(((move.to as NSString).deletingLastPathComponent as NSString).lastPathComponent)
                            .foregroundStyle(.secondary).frame(width: 180, alignment: .leading).lineLimit(1)
                    }
                }
            }
            .themedCard()
            HStack {
                Button("Undo Last Move") {
                    let count = Organizer.undo()
                    ToolWindow.alert("Put back \(count) files")
                    state.refresh()
                }
                .disabled(!state.canUndo)
                Spacer()
                Button("Move \(chosen.count) Files") {
                    let count = Organizer.apply(chosen)
                    let left = chosen.count - count
                    ToolWindow.alert("Moved \(count) files", (left > 0 ? "\(left) couldn't be moved: in use, locked, gone, or the name is now taken. " : "")
                        + (count > 0 ? "Undo Last Move puts them back." : ""))
                    state.refresh()
                }
                .buttonStyle(Prominent())
                .disabled(chosen.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 380)
        .onAppear { state.refresh() }
    }
}

// MARK: - Duplicate cleaner

struct CopyGroup: Identifiable {
    let id: String
    /// True when the files are byte for byte the same, false for pictures that only look alike.
    let exact: Bool
    let files: [URL]
}

private func fileSize(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
}

private func digest(_ url: URL) -> String? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    var hasher = SHA256()
    do {
        while let block = try autoreleasepool(invoking: { try file.read(upToCount: 1 << 20) }), !block.isEmpty {
            hasher.update(data: block)
        }
    } catch { return nil }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

private final class CleanerState: ObservableObject {
    @Published var groups: [CopyGroup] = []
    @Published var keep: [String: Set<String>] = [:]
    @Published var status = "Choose a folder to check. Nothing is removed without asking."
    @Published var busy = false
    @Published var similar = true
    private var folder: URL?

    func scan(_ folder: URL) {
        self.folder = folder
        busy = true
        groups = []
        status = "Looking…"
        let similar = self.similar
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [URL] = []
            if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let url as URL in walker {
                    if ["node_modules", "Library"].contains(url.lastPathComponent) { walker.skipDescendants(); continue }
                    if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(url) }
                    if files.count >= 100_000 { break }
                }
            }
            var found: [CopyGroup] = []
            var grouped = Set<String>()
            let sameSize = Dictionary(grouping: files.filter { fileSize($0) > 0 }, by: fileSize).values.filter { $0.count > 1 }
            for set in sameSize {
                let byContent = Dictionary(grouping: set.compactMap { url in digest(url).map { (url, $0) } }, by: { $0.1 })
                for (hash, matches) in byContent where matches.count > 1 {
                    let urls = matches.map { $0.0 }.sorted { $0.path.count < $1.path.count }
                    found.append(CopyGroup(id: hash, exact: true, files: urls))
                    grouped.formUnion(urls.map(\.path))
                }
            }
            if similar { found += Self.alike(files.filter { Extractor.images.contains($0.pathExtension.lowercased()) && !grouped.contains($0.path) }) }
            found.sort { fileSize($0.files[0]) * Int64($0.files.count) > fileSize($1.files[0]) * Int64($1.files.count) }
            DispatchQueue.main.async {
                // The shortest path is kept by default; exact copies only, never look-alikes.
                self.keep = Dictionary(found.map { group in
                    (group.id, group.exact ? Set([group.files[0].path]) : Set(group.files.map(\.path)))
                }, uniquingKeysWith: { a, _ in a })
                self.groups = found
                self.busy = false
                self.status = found.isEmpty ? "No duplicates found." : "\(found.count) sets. Ticked files are kept."
            }
        }
    }

    /// Photos that look alike: resized, re-saved or taken a moment apart.
    private static func alike(_ files: [URL]) -> [CopyGroup] {
        var prints: [(URL, VNFeaturePrintObservation)] = []
        for url in files.prefix(5000) {
            autoreleasepool {
                guard let image = Extractor.thumbnail(url, maxSide: 360) else { return }
                let request = VNGenerateImageFeaturePrintRequest()
                request.revision = VNGenerateImageFeaturePrintRequestRevision1
                try? VNImageRequestHandler(cgImage: image).perform([request])
                if let mark = request.results?.first { prints.append((url, mark as VNFeaturePrintObservation)) }
            }
        }
        var used = Set<Int>()
        var out: [CopyGroup] = []
        for i in prints.indices where !used.contains(i) {
            var set = [prints[i].0]
            for j in (i + 1)..<prints.count where !used.contains(j) {
                var distance: Float = 100
                try? prints[i].1.computeDistance(&distance, to: prints[j].1)
                // Revision 1 distances: below about 9 is the same scene.
                if distance < 9 { set.append(prints[j].0); used.insert(j) }
            }
            if set.count > 1 {
                out.append(CopyGroup(id: "like " + prints[i].0.path, exact: false, files: set.sorted { fileSize($0) > fileSize($1) }))
            }
        }
        return out
    }

    var extras: [URL] {
        groups.flatMap { group -> [URL] in
            let kept = keep[group.id] ?? []
            // With nothing ticked, leave the set alone instead of removing every copy.
            return kept.isEmpty ? [] : group.files.filter { !kept.contains($0.path) }
        }
    }

    func trash() {
        // Files can be deleted or moved after the scan. A set whose ticked copies have all gone is left
        // alone, or this would remove the last copy.
        let stale = groups.filter { group in
            !(keep[group.id] ?? []).contains { FileManager.default.fileExists(atPath: $0) }
                && !(keep[group.id] ?? []).isEmpty
        }
        if !stale.isEmpty {
            ToolWindow.alert("Files changed since the check", "Nothing was removed. The folder is being checked again.")
            if let folder { scan(folder) }
            return
        }
        let urls = extras.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { if let folder { scan(folder) }; return }
        let size = byteText(urls.reduce(0) { $0 + fileSize($1) })
        guard ToolWindow.confirm("Move \(urls.count) files to the Trash?", "\(size). You can put them back from the Trash.", "Move to Trash") else { return }
        NSWorkspace.shared.recycle(urls) { moved, _ in
            DispatchQueue.main.async {
                AppController.shared.searchModel.remove(moved.keys.map(\.path))
                AppController.shared.index.rescan(force: true)
                if let folder = self.folder { self.scan(folder) }
            }
        }
    }

    /// Keeps every file where it is but makes identical copies share one set of bytes on disk (APFS).
    func share() {
        let sets = groups.filter(\.exact)
        guard ToolWindow.confirm("Free space and keep every copy?",
                                 "Identical files will share storage. Each still opens and edits on its own. Works on APFS disks.",
                                 "Free Space") else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var done = 0
            var saved: Int64 = 0
            for group in sets {
                guard let first = group.files.first else { continue }
                for other in group.files.dropFirst() where Self.clone(first, over: other, expecting: group.id) {
                    done += 1
                    saved += fileSize(other)
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                self.status = "Shared storage for \(done) copies, up to \(byteText(saved))."
            }
        }
    }

    private static func clone(_ source: URL, over target: URL, expecting hash: String) -> Bool {
        // Either file may have changed since the scan.
        guard digest(source) == hash, digest(target) == hash else { return false }
        let part = target.deletingLastPathComponent().appendingPathComponent(".origin-clone-" + UUID().uuidString)
        guard clonefile(source.path, part.path, 0) == 0 else { return false }
        defer { try? FileManager.default.removeItem(at: part) }
        // The clone carries the source's notes (such as where it came from); the target keeps its own.
        let length = listxattr(part.path, nil, 0, 0)
        if length > 0 {
            var names = [CChar](repeating: 0, count: length)
            _ = listxattr(part.path, &names, length, 0)
            for name in names.split(separator: 0) { _ = removexattr(part.path, Array(name) + [0], 0) }
        }
        return (try? FileManager.default.replaceItemAt(target, withItemAt: part)) != nil
    }
}

struct CleanerView: View {
    @StateObject private var state = CleanerState()

    var body: some View {
        VStack(alignment: .leading, spacing: Metric.gap) {
            HStack {
                Button("Check a Folder…") { if let folder = chooseFolder() { state.scan(folder) } }
                Toggle("Also find look-alike photos", isOn: $state.similar)
                Spacer()
                if state.busy { ProgressView().controlSize(.small) }
            }
            .disabled(state.busy)
            Text(state.status).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(state.groups) { group in row(group) }
                }
                .padding(10)
            }
            .themedCard()
            HStack {
                Button("Keep All, Share Storage") { state.share() }
                    .disabled(state.busy || !state.groups.contains { $0.exact })
                Spacer()
                Button("Move \(state.extras.count) Unticked to Trash") { state.trash() }
                    .disabled(state.busy || state.extras.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 440)
    }

    private func row(_ group: CopyGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.exact ? "Identical" : "Look alike").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(group.files, id: \.path) { url in card(group, url) }
                }
            }
        }
    }

    private func card(_ group: CopyGroup, _ url: URL) -> some View {
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return VStack(alignment: .leading, spacing: 3) {
            Button { MatchViewer.show(url, hit: nil, words: []) } label: {
                Image(nsImage: preview(url)).resizable().scaledToFit().frame(width: 170, height: 120)
            }
            .buttonStyle(.plain)
            Toggle(url.lastPathComponent, isOn: Binding(
                get: { state.keep[group.id]?.contains(url.path) == true },
                set: { if $0 { state.keep[group.id, default: []].insert(url.path) } else { state.keep[group.id]?.remove(url.path) } }))
                .lineLimit(1).truncationMode(.middle)
            Text(byteText(fileSize(url)) + (changed.map { "  ·  " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
        }
        .frame(width: 180, alignment: .leading)
    }

    private func preview(_ url: URL) -> NSImage {
        if Extractor.images.contains(url.pathExtension.lowercased()), let image = Extractor.thumbnail(url, maxSide: 340) {
            return NSImage(cgImage: image, size: .zero)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

// MARK: - Private vault

private final class VaultState: ObservableObject {
    @Published var open = false
    @Published var items: [Vault.Item] = []
    @Published var message = ""

    func reveal() {
        Vault.authenticate("open your private files") { ok in
            self.open = ok
            self.items = ok ? Vault.items() : []
        }
    }
}

struct VaultView: View {
    @StateObject private var state = VaultState()

    var body: some View {
        VStack(alignment: .leading, spacing: Metric.gap) {
            if state.open {
                Text("Locked files are encrypted and never appear in search.").font(.caption).foregroundStyle(.secondary)
                List(state.items) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name).lineLimit(1)
                            Text("\(byteText(item.size))  ·  from \((item.original as NSString).abbreviatingWithTildeInPath)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Unlock") {
                            do {
                                let url = try Vault.unlock(item)
                                state.items = Vault.items()
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } catch { ToolWindow.alert("Couldn't unlock \(item.name)", error.localizedDescription) }
                        }
                    }
                }
                .themedCard()
                Text(state.message).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Lock Files…") { add() }.buttonStyle(Prominent())
                    Spacer()
                    Button("Recovery Key…") { showKey() }
                    Button("Enter Recovery Key…") { enterKey() }
                    Button("Close Vault") { state.open = false; state.items = [] }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
                    Text("Private Vault").font(.headline)
                    Button("Open with Touch ID or Password") { state.reveal() }.buttonStyle(Prominent())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 360)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Lock"
        guard panel.runModal() == .OK else { return }
        VaultActions.lock(panel.urls)
        state.items = Vault.items()
    }

    private func showKey() {
        guard let key = Vault.recoveryKey() else { ToolWindow.alert("The key couldn't be read"); return }
        if ToolWindow.confirm("Recovery key", "\(key)\n\nKeep it somewhere safe and private. It is the only way back in if your keychain is lost.", "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(key, forType: .string)
        }
    }

    private func enterKey() {
        let alert = NSAlert()
        alert.messageText = "Enter your recovery key"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        state.message = Vault.restore(field.stringValue) ? "Key restored." : "That key doesn't open this vault."
    }
}

enum VaultActions {
    /// Explains what locking does, then locks. Call on the main thread.
    static func lock(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) files"
        guard ToolWindow.confirm("Lock \(what) in the Private Vault?",
                                 "An encrypted copy is made and checked, then the original is deleted (not sent to the Trash). "
                                    + "Save your recovery key from the vault window. Backups made earlier are not affected.",
                                 "Lock") else { return }
        var failed: [String] = []
        var locked: [String] = []
        for url in urls {
            do { try Vault.lock(url); locked.append(url.path) }
            catch { failed.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        AppController.shared.searchModel.remove(locked)
        AppController.shared.index.rescan(force: true)
        if !failed.isEmpty { ToolWindow.alert("Some files weren't locked", failed.joined(separator: "\n")) }
    }

    static func showVault() { ToolWindow.show("Private Vault", width: 620, height: 440, VaultView()) }
    static func showOrganizer() { ToolWindow.show("Organize a Folder", width: 640, height: 500, OrganizerView()) }
    static func showCleaner() { ToolWindow.show("Duplicate Cleaner", width: 760, height: 580, CleanerView()) }
}
