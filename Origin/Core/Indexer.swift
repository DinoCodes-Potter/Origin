import AppKit
import Combine
import CoreServices
import Foundation

/// Keeps the content index up to date: a full pass at launch, then only what changes.
final class Indexer: ObservableObject {
    static let shared = Indexer()

    @Published private(set) var running = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var current = ""
    @Published private(set) var paused: String?
    /// Paused from a button. Remembered, so it stays paused after a restart.
    @Published private(set) var held = Indexer.userPaused

    static var userPaused: Bool { UserDefaults.standard.bool(forKey: "indexingPaused") }
    /// Counts presses of Pause, so a file interrupted part way is never saved as finished.
    private static let pauses = Locked(0)

    func setPaused(_ pause: Bool) {
        if pause { Self.pauses.set(Self.pauses.get() + 1) }
        UserDefaults.standard.set(pause, forKey: "indexingPaused")
        held = pause
        if !pause { paused = nil }
    }

    /// For the other background readers. Blocks while indexing is paused.
    static func holdWhilePaused() {
        while userPaused { Thread.sleep(forTimeInterval: 0.5) }
    }

    private let queue = DispatchQueue(label: "origin.indexer", qos: .utility)
    private let generation = Locked(0)
    private var stream: FSEventStreamRef?
    /// Changed paths waiting to be read.
    private let inbox = Locked(Set<String>())
    /// Main thread only.
    private var flushWaiting = false
    private var checkAgain = false
    private var timer: Timer?
    private var lastCheck = Date.distantPast
    /// The outcome of the last check, shown in Settings.
    @Published private(set) var checked: String?

    private init() {
        // Events can be missed while the Mac sleeps.
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            self?.checkForNew()
        }
    }

    /// Reads only what is new or changed and drops what is gone. The index is kept.
    func checkForNew() {
        guard Self.on, Onboarding.completed else { return }
        if running { checkAgain = true; return }
        watch()
        reindex()
    }

    /// For moments such as opening the window, without walking the folders every time.
    func checkIfStale() {
        if Date().timeIntervalSince(lastCheck) > (Self.wholeMac ? 3600 : 300) { checkForNew() }
    }

    static var on: Bool { UserDefaults.standard.object(forKey: "libraryOn") as? Bool ?? true }

    static var folders: [String] {
        get {
            if let saved = UserDefaults.standard.stringArray(forKey: "libraryFolders") { return saved }
            return ["Desktop", "Documents", "Downloads", "Pictures", "Movies"].map { NSHomeDirectory() + "/" + $0 }
        }
        set { UserDefaults.standard.set(newValue, forKey: "libraryFolders") }
    }

    private static let skipped: Set<String> = ["node_modules", "Library", "DerivedData", "__pycache__", "venv", "Pods", "build", "target"]

    static var wholeMac: Bool { folders.contains("/") }

    static func inside(_ path: String, _ root: String) -> Bool { path.hasPrefix(root == "/" ? root : root + "/") }

    /// Left out even when the whole Mac is chosen: devices, second views of the same disk, swap and temporary
    /// files, the Trash, version-control internals, and the folders that hold keys and passwords.
    static func blocked(_ path: String) -> Bool {
        let roots = ["/dev", "/Volumes", "/System/Volumes", "/net", "/cores", "/.vol", "/private/var/vm",
                     "/private/var/folders", "/private/tmp"]
        if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) && !folders.contains(where: { $0 != "/" && inside(path, $0) }) { return true }
        let names: Set<String> = [".git", ".Trash", ".Trashes", ".ssh", ".gnupg", "Keychains", ".Spotlight-V100", ".fseventsd"]
        return path.split(separator: "/").contains { names.contains(String($0)) || $0.hasSuffix(".originvault") }
    }

    private static func allowed(_ path: String) -> Bool {
        let whole = wholeMac
        if whole {
            if blocked(path) { return false }
        } else {
            let parts = path.split(separator: "/")
            if parts.contains(where: { $0.hasPrefix(".") }) { return false }
            // Inside an app or a photo library there is nothing a person would search for.
            if parts.dropLast().contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".originvault") }) { return false }
        }
        if path.hasPrefix(Library.folder.path) || path.hasPrefix(Vault.folder.path) { return false }
        if SourceIndex.excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
        // Folder names are only skipped below a chosen folder, never the chosen folder itself.
        guard let root = folders.first(where: { inside(path, $0) }) else { return false }
        if whole { return true }
        return !path.dropFirst(root.count).split(separator: "/").dropLast().contains { skipped.contains(String($0)) }
    }

    func start() {
        guard Self.on, Onboarding.completed else { return }
        watch()
        reindex()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            self?.checkIfStale()
            NameIndex.shared.refresh()
            // Redoes anything read while the person's own model server was off.
            if LocalAI.embedder != nil, Embedder.active == .custom {
                DispatchQueue.global(qos: .utility).async { Library.shared.upgradeVectors() }
            }
        }
        DispatchQueue.global(qos: .utility).async {
            Library.shared.upgradeVectors()
            DeepMedia.shared.catchUp()
        }
    }

    func stop() {
        generation.set(generation.get() + 1)
        unwatch()
        timer?.invalidate()
        timer = nil
        checkAgain = false
        running = false
        current = ""
        paused = nil
    }

    /// Call after folders or settings change.
    func restart() {
        stop()
        start()
    }

    /// Turns content indexing on and lifts any pause, so that reading really starts.
    func turnOn() {
        UserDefaults.standard.set(true, forKey: "libraryOn")
        setPaused(false)
        restart()
    }

    func rebuild() {
        stop()
        // Asking for a new index means wanting one, even after "Delete Index and Turn Off".
        UserDefaults.standard.set(true, forKey: "libraryOn")
        setPaused(false)
        queue.async {
            Library.shared.erase()
            DispatchQueue.main.async { self.start() }
        }
    }

    // MARK: Full pass

    private func reindex() {
        let ticket = generation.get() + 1
        generation.set(ticket)
        running = true
        lastCheck = Date()
        checked = nil
        queue.async { [self] in
            let alive = { self.generation.get() == ticket }
            recoverFromCrash()
            let known = Library.shared.stamps()
            var seen = Set<String>()
            var work: [(String, Int64, String)] = []
            var scannedRoots: [String] = []
            for root in Self.folders {
                // An unplugged drive keeps its entries until it comes back.
                guard FileManager.default.fileExists(atPath: root),
                      let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                                  includingPropertiesForKeys: nil,
                                                                  options: Self.wholeMac ? [] : [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                scannedRoots.append(root)
                // One pool per item, or temporary objects pile up until the whole walk ends.
                while autoreleasepool(invoking: { () -> Bool in
                    guard alive(), let url = walker.nextObject() as? URL else { return false }
                    if Self.prune(url) { walker.skipDescendants(); return true }
                    let path = url.path
                    guard Self.allowed(path), let info = Self.info(path), seen.insert(path).inserted else { return true }
                    if known[path] != info.stamp { work.append((path, info.size, info.stamp)) }
                    return true
                }) {}
                // A half-finished walk must not be mistaken for "these files are gone".
                if !alive() { return }
            }
            let gone = known.keys.filter { path in
                !seen.contains(path) && (scannedRoots.contains { Self.inside(path, $0) }
                    || !Self.folders.contains { Self.inside(path, $0) })
            }
            Library.shared.remove(Array(gone))
            // Quick things first: text is searchable in minutes even when there are hours of video.
            // Your own files before the system's.
            work.sort { a, b in
                let p = Self.inHome(a.0), q = Self.inHome(b.0)
                if p != q { return p }
                let x = Self.cost(a.0, a.1), y = Self.cost(b.0, b.1)
                return x != y ? x < y : a.1 < b.1
            }
            let found = work.count
            publish { $0.total = found; $0.done = 0 }
            process(work, alive: alive)
            publish {
                guard alive() else { return }
                $0.running = false
                $0.current = ""
                $0.checked = found == 0 ? "Everything is up to date." : "Read \(found) new or changed files."
                if $0.checkAgain { $0.checkAgain = false; $0.checkForNew() }
            }
        }
    }

    /// Small text first, then photos, so both are searchable early. Big text and media come later.
    private static func cost(_ path: String, _ size: Int64) -> Int {
        let ext = (path as NSString).pathExtension.lowercased()
        if Extractor.videos.contains(ext) || Extractor.sounds.contains(ext) { return 4 }
        if Extractor.images.contains(ext) { return 1 }
        if ext == "pdf" { return 2 }
        return size < 100_000 ? 0 : 3
    }

    private static func prune(_ url: URL) -> Bool {
        wholeMac ? blocked(url.path) : skipped.contains(url.lastPathComponent)
    }

    static func inHome(_ path: String) -> Bool { inside(path, NSHomeDirectory()) && !inside(path, NSHomeDirectory() + "/Library") }

    /// nil for folders, empty files and cloud files that reading would download.
    private static func info(_ path: String) -> (size: Int64, stamp: String)? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        var url = URL(fileURLWithPath: path)
        url.removeAllCachedResourceValues()
        guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true,
              let size = v.fileSize, size > 0, v.ubiquitousItemDownloadingStatus != .notDownloaded else { return nil }
        let ext = url.pathExtension.lowercased()
        // Turning on speech or picture reading must re-read the files it affects.
        var flags = ""
        if Extractor.videos.contains(ext) || Extractor.sounds.contains(ext) { flags += Extractor.listens ? "s" : "" }
        // Re-reads recordings once, to give each one a searchable description.
        if Extractor.sounds.contains(ext) { flags += "a2" }
        if Extractor.videos.contains(ext) || Extractor.images.contains(ext) || ext == "pdf" { flags += Extractor.looksAtPictures ? "p" : "" }
        // Adding or updating the picture model re-reads photos and videos once.
        if Extractor.videos.contains(ext) || Extractor.images.contains(ext), Extractor.sees { flags += Sight.version }
        let time = Int(v.contentModificationDate?.timeIntervalSince1970 ?? 0)
        return (Int64(size), "\(size)-\(time)-\(flags)")
    }

    private static let inFlight = "libraryReading"

    /// A file that took the app down last time is recorded as empty instead of being tried forever.
    private func recoverFromCrash() {
        guard let path = UserDefaults.standard.string(forKey: Self.inFlight) else { return }
        UserDefaults.standard.removeObject(forKey: Self.inFlight)
        if let info = Self.info(path) { Library.shared.replace(path: path, stamp: info.stamp, chunks: []) }
    }

    private func waitForGoodConditions(_ alive: () -> Bool) {
        while alive() {
            let info = ProcessInfo.processInfo
            var reason: String?
            if Self.userPaused { reason = "Indexing is paused" }
            else if info.isLowPowerModeEnabled { reason = "Paused in Low Power Mode" }
            else if info.thermalState == .serious || info.thermalState == .critical { reason = "Paused while the Mac is hot" }
            publish { if $0.paused != reason { $0.paused = reason } }
            if reason == nil { return }
            Thread.sleep(forTimeInterval: Self.userPaused ? 0.5 : 10)
        }
    }

    private func process(_ work: [(String, Int64, String)], alive: () -> Bool, nested: Bool = false) {
        for (index, item) in work.enumerated() {
            // Pausing drops the file being read; it starts again on resume.
            var finished = false
            while !finished {
            waitForGoodConditions(alive)
            if !alive() { return }
            // Fresh changes jump the queue, so a long first pass doesn't hold them back.
            if !nested { drain(alive) }
            let path = item.0
            // It may have gone, changed or been read since the list was made.
            guard let info = Self.info(path), Library.shared.stamp(of: path) != info.stamp else {
                if !FileManager.default.fileExists(atPath: path) { Library.shared.remove([path]) }
                break
            }
            let (size, stamp) = info
            publish { $0.current = (path as NSString).lastPathComponent; if !nested { $0.done = index } }
            autoreleasepool {
                // A deliberate quit mid-file must not look like a crash, so this is cleared on stop too.
                UserDefaults.standard.set(path, forKey: Self.inFlight)
                let press = Self.pauses.get()
                // Written inline: `alive` can't be stored in a variable's closure.
                let going = { !Self.userPaused && press == Self.pauses.get() }
                if let chunks = Extractor.chunks(for: URL(fileURLWithPath: path), size: size,
                                                 keepGoing: { alive() && going() }) {
                    finished = Library.shared.replace(path: path, stamp: stamp, chunks: chunks,
                                                      keepGoing: { alive() && going() })
                } else {
                    finished = !Self.userPaused && press == Self.pauses.get()
                }
                UserDefaults.standard.removeObject(forKey: Self.inFlight)
            }
            }
        }
        if nested { return }
        publish { $0.done = work.count }
        DispatchQueue.global(qos: .utility).async { DeepMedia.shared.catchUp() }
        Sight.shared.rest()
        Memory.used()
    }

    private func publish(_ change: @escaping (Indexer) -> Void) {
        DispatchQueue.main.async { change(self) }
    }

    /// Called when the app quits normally.
    func quit() { UserDefaults.standard.removeObject(forKey: Self.inFlight) }

    // MARK: Watching for changes

    private func watch() {
        unwatch()
        let roots = Self.folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let indexer = Unmanaged<Indexer>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray as? [String] ?? []
            indexer.noticed(list)
            // macOS drops events in a flood and asks for a fresh look instead.
            if (0..<count).contains(where: { flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }) {
                // Later, because checking replaces the stream that is calling us.
                DispatchQueue.main.async { indexer.checkForNew() }
            }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let made = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, roots as CFArray,
                                             FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, flags) else { return }
        FSEventStreamSetDispatchQueue(made, DispatchQueue.main)
        FSEventStreamStart(made)
        stream = made
    }

    private func unwatch() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Main thread. The wait is never restarted, so a busy log or dev server can't hold other files back.
    private func noticed(_ paths: [String]) {
        // The data volume can be reported under its mount point; it is the same file.
        let data = "/System/Volumes/Data"
        let wanted = paths.map { $0.hasPrefix(data + "/") ? String($0.dropFirst(data.count)) : $0 }.filter(Self.allowed)
        guard !wanted.isEmpty else { return }
        inbox.change { $0.formUnion(wanted) }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushWaiting else { return }
        flushWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            self.flushWaiting = false
            self.queue.async {
                let ticket = self.generation.get()
                let alive = { self.generation.get() == ticket }
                if self.inbox.get().isEmpty { return }
                self.publish { $0.running = true }
                self.drain(alive)
                self.publish { if alive() { $0.running = false; $0.current = "" } }
            }
        }
    }

    /// On `queue`. Takes everything waiting in the inbox.
    private func drain(_ alive: () -> Bool) {
        guard Self.on, alive() else { return }
        var batch: Set<String> = []
        inbox.change { batch = $0; $0 = [] }
        guard !batch.isEmpty else { return }
        let fm = FileManager.default
        var gone: [String] = []
        var found: Set<String> = []
        var later: [String] = []
        for path in batch {
            let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
            if type == nil {
                // An unplugged drive keeps its entries until it comes back.
                if Self.folders.contains(where: { Self.inside(path, $0) && fm.fileExists(atPath: $0) }) { gone.append(path) }
            } else if type == .typeDirectory {
                // A renamed or moved-in folder sends one event, for itself only.
                found.formUnion(Self.files(in: path))
                gone += Library.shared.paths(under: path).filter { !fm.fileExists(atPath: $0) }
            } else {
                found.insert(path)
            }
        }
        for path in gone { gone += Library.shared.paths(under: path) }
        Library.shared.remove(gone)

        var work: [(String, Int64, String)] = []
        for path in found {
            guard let info = Self.info(path), Library.shared.stamp(of: path) != info.stamp else { continue }
            // A large file still being written is read once it has been quiet for a moment.
            let written = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if info.size > 5_000_000, let written, abs(written.timeIntervalSinceNow) < 3 { later.append(path); continue }
            work.append((path, info.size, info.stamp))
        }
        if !later.isEmpty { DispatchQueue.main.async { self.noticed(later) } }
        guard !work.isEmpty else { return }
        work.sort { Self.cost($0.0, $0.1) < Self.cost($1.0, $1.1) }
        process(work, alive: alive, nested: true)
    }

    private static func files(in folder: String) -> [String] {
        let url = URL(fileURLWithPath: folder)
        let package = !wholeMac && (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        guard !package, !prune(url),
              let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                          options: wholeMac ? [] : [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        while autoreleasepool(invoking: { () -> Bool in
            guard let next = walker.nextObject() as? URL else { return false }
            if prune(next) { walker.skipDescendants(); return true }
            if allowed(next.path) { out.append(next.path) }
            return true
        }) {}
        return out
    }
}
