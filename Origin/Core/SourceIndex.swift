import Combine
import Darwin
import Foundation
import Vision

/// Every file in your Downloads, Desktop and Documents folders that macOS recorded a download origin for.
/// Also indexes screenshots, whose text is read on device.
final class SourceIndex: ObservableObject {
    @Published private(set) var records: [FileRecord] = []
    @Published private(set) var isGathering = true
    @Published private(set) var texts: [String: String] = [:]
    private let ocrQueue = DispatchQueue(label: "origin.ocr", qos: .background)
    @Published private(set) var scannedFolders: [String] = []

    private let queue = DispatchQueue(label: "origin.scan", qos: .userInitiated)
    /// Only touched on `queue`: lets an unchanged scan skip publishing 300,000 records again.
    private var lastFound: [FileRecord]?
    private var rescanAgain = false
    private var ocrRunning = false
    private var ocrPending: [FileRecord]?
    private var scanning = false
    private var lastScan = Date.distantPast
    private var timer: Timer?

    static let attributeName = "com.apple.metadata:kMDItemWhereFroms"
    private static let maxFiles = 300_000

    /// Folders that browsers and Mail save into. Reading them is what makes macOS show its
    /// "Origin would like to access your Downloads folder" prompts.
    static var roots: [URL] {
        let fm = FileManager.default
        var urls: [URL] = []
        for dir in [FileManager.SearchPathDirectory.downloadsDirectory, .desktopDirectory, .documentDirectory] {
            if let url = fm.urls(for: dir, in: .userDomainMask).first { urls.append(url) }
        }
        // A custom screenshot folder, if one is set outside the three above.
        if let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
            if !urls.contains(where: { url.path == $0.path || url.path.hasPrefix($0.path + "/") }) { urls.append(url) }
        }
        return urls
    }

    /// Folders the person left out in Settings, one path per line.
    static var excluded: [String] {
        (UserDefaults.standard.string(forKey: "excludedFolders") ?? "").split(separator: "\n").map(String.init)
    }

    static func isExcluded(_ path: String, _ list: [String]) -> Bool {
        list.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func start() {
        // Show last launch's list at once. Same serial queue, so it lands before the fresh scan.
        queue.async { [weak self] in
            guard let data = try? Data(contentsOf: Self.cacheFile),
                  let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
            let old = saved.map { FileRecord(path: $0.path, name: $0.name, size: $0.size, added: $0.added, source: $0.source) }
            DispatchQueue.main.async {
                self?.records = old
                self?.isGathering = false
                self?.readScreenshots(old.filter(Media.wanted))
            }
        }
        rescan(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.rescan(minInterval: 120)
        }
    }

    /// Cheap to call often: ignored if a scan is running or one finished within `minInterval`.
    func rescan(force: Bool = false, minInterval: TimeInterval = 5) {
        // Reading these folders raises macOS prompts, which wait for the intro's permissions page.
        guard Onboarding.completed else { return }
        // A forced rescan (after trashing or moving files) must not be lost to one already running.
        if scanning { if force { rescanAgain = true }; return }
        guard force || Date().timeIntervalSince(lastScan) > minInterval else { return }
        scanning = true
        let roots = Self.roots
        queue.async { [weak self] in
            let found = Self.scan(roots: roots) { partial in
                // First launch only: fill the list while the scan is still running.
                DispatchQueue.main.async {
                    if let self, self.isGathering || (self.records.count < partial.count && self.lastScan == .distantPast) {
                        self.records = partial
                    }
                }
            }
            guard let self else { return }
            let changed = found != self.lastFound
            self.lastFound = found
            if changed {
                let saved = found.map { Saved(path: $0.path, name: $0.name, size: $0.size, added: $0.added, source: $0.source) }
                try? FileManager.default.createDirectory(at: Self.cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(saved).write(to: Self.cacheFile, options: .atomic)
            }
            DispatchQueue.main.async {
                if changed {
                    self.records = found
                    self.readScreenshots(found.filter(Media.wanted))
                }
                self.scannedFolders = roots.map { $0.lastPathComponent }
                self.isGathering = false
                self.lastScan = Date()
                self.scanning = false
                if self.rescanAgain { self.rescanAgain = false; self.rescan(force: true) }
            }
        }
    }

    // MARK: Screenshot text (on device, cached so each image is read once)

    private struct Entry: Codable { let stamp: String; let text: String }

    func readScreenshots(_ shots: [FileRecord]) {
        // One pass at a time; a newer list waits its turn instead of racing the running one.
        guard !ocrRunning else { ocrPending = shots; return }
        ocrRunning = true
        ocrQueue.async { [weak self] in
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Origin")
            let file = dir.appendingPathComponent("ocr.json")
            let old = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
            var fresh: [String: Entry] = [:]
            var unsaved = 0
            func publish(final: Bool) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // Mid-pass keep entries not reached yet; the last write drops screenshots that no longer exist.
                let merged = final ? fresh : old.merging(fresh) { $1 }
                try? JSONEncoder().encode(merged).write(to: file, options: .atomic)
                let texts = fresh.mapValues(\.text)
                DispatchQueue.main.async { if self?.texts != texts { self?.texts = texts } }
            }
            for shot in shots {
                let stamp = "\(shot.size)-\(shot.added.timeIntervalSince1970)"
                if let hit = old[shot.path], hit.stamp == stamp { fresh[shot.path] = hit; continue }
                if Indexer.userPaused { publish(final: false); Indexer.holdWhilePaused() }
                autoreleasepool { fresh[shot.path] = Entry(stamp: stamp, text: Media.describe(shot.url)) }
                Thread.sleep(forTimeInterval: 0.2)
                unsaved += 1
                if unsaved == 40 { publish(final: false); unsaved = 0 }
            }
            publish(final: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.ocrRunning = false
                if let next = self.ocrPending { self.ocrPending = nil; self.readScreenshots(next) }
            }
        }
    }

    // MARK: Scanning (runs off the main thread)

    private struct Saved: Codable { let path, name: String; let size: Int64; let added: Date; let source: Source }
    private static var cacheFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Origin/records.json")
    }

    private static func scan(roots: [URL], progress: ([FileRecord]) -> Void) -> [FileRecord] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey, .nameKey]
        var out: [FileRecord] = []
        var visited = 0
        var reported = Date()

        let skip = Set(excluded)

        for root in roots where !skip.contains(root.path) {
            guard let walker = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            var full = false
            // One pool per item, or temporary objects pile up until the whole walk ends.
            while !full, autoreleasepool(invoking: { () -> Bool in
                guard let url = walker.nextObject() as? URL else { return false }
                visited += 1
                if visited > maxFiles { full = true; return false }

                let name = url.lastPathComponent
                if skip.contains(url.path) && !url.hasDirectoryPath { return true }
                if skip.contains(url.path) || name == "node_modules" || name == "Library" && url.deletingLastPathComponent() == root {
                    walker.skipDescendants()
                    return true
                }

                let isShot = ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased())
                    && (getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) > 0
                        || name.hasPrefix("Screenshot ") || name.hasPrefix("Screen Shot "))
                let source: Source
                if let froms = whereFroms(atPath: url.path), let parsed = Source.parse(froms) {
                    source = parsed
                } else if isShot {
                    source = Source(kind: .screenshot, downloadURL: nil, pageURL: nil, site: "Screenshots", searchText: "screenshot")
                } else {
                    return true
                }

                let values = try? url.resourceValues(forKeys: Set(keys))
                let added = values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast
                let size = Int64(values?.fileSize ?? 0)
                out.append(FileRecord(path: url.path, name: name, size: size, added: added, source: source))
                if Date().timeIntervalSince(reported) > 0.5 {
                    reported = Date()
                    progress(sorted(out))
                }
                return true
            }) {}
            if full { break }
        }
        return sorted(out)
    }

    private static func sorted(_ records: [FileRecord]) -> [FileRecord] {
        records.sorted { $0.added > $1.added }
    }

    /// Reads the extended attribute macOS stores as a binary property list of strings.
    private static func whereFroms(atPath path: String) -> [String]? {
        let size = getxattr(path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = getxattr(path, attributeName, &buffer, size, 0, XATTR_NOFOLLOW)
        guard read > 0 else { return nil }
        let data = Data(buffer.prefix(read))
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return plist as? [String]
    }
}
