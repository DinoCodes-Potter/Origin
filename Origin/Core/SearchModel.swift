import PDFKit
import AppKit
#if canImport(FoundationModels)
import FoundationModels
#endif
import AppKit
import Combine
import CoreServices
import Foundation

/// A value that background queues can read while the main thread updates it.
final class Locked<Value> {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ new: Value) { lock.lock(); value = new; lock.unlock() }
    func change(_ edit: (inout Value) -> Void) { lock.lock(); defer { lock.unlock() }; edit(&value) }
}

enum ResultSort: String, CaseIterable, Identifiable {
    case best = "Best match", newest = "Newest", largest = "Largest", name = "Name"
    var id: String { rawValue }

    func apply(_ records: [FileRecord]) -> [FileRecord] {
        switch self {
        case .best: return records
        case .newest: return records.sorted { $0.added > $1.added }
        case .largest: return records.sorted { $0.size > $1.size }
        case .name: return records.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

final class SearchModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { literal = false; settled = nil; recompute() } } }
    @Published var site: String? = nil { didSet { if site != oldValue { recompute() } } }
    @Published var category: Category = .all {
        didSet {
            guard category != oldValue else { return }
            if category != .all, !manual.isEmpty { manual = [] } else { recompute() }
        }
    }
    /// Extensions picked by hand. While any are set, the automatic filter stays out of the way.
    @Published var manual: Set<String> = [] {
        didSet {
            guard manual != oldValue else { return }
            manualBox.set(manual)
            if !manual.isEmpty, category != .all { category = .all } else { recompute() }
        }
    }
    /// The person took the automatic filter off this query.
    @Published var literal = false { didSet { if literal && !oldValue { recompute() } } }
    private let manualBox = Locked<Set<String>>([])
    @Published var range: TimeRange = .any { didSet { if range != oldValue { recompute() } } }
    @Published var inside = true { didSet { if inside != oldValue { recompute() } } }
    @Published var selection: Set<String> = []
    @Published var minSize: Int64 = 0 { didSet { if minSize != oldValue { recompute() } } }
    /// True when a typed path matched nothing and the list holds near misses instead.
    @Published private(set) var nearMiss = false
    @Published private(set) var recallNote: String?
    /// The file open in Quick Look, or nil.
    @Published var preview: URL? { didSet { if preview != nil { settle() } } }
    @Published var sort: ResultSort = .best { didSet { if sort != oldValue { recompute() } } }

    @Published private(set) var results: [FileRecord] = []
    /// Every match, including those beyond the rows the list shows.
    @Published private(set) var total = 0
    /// A search source stopped at its safety limit, so there may be more than `total`.
    @Published private(set) var capped = false
    @Published private(set) var sites: [Finder.SiteCount] = []
    @Published private(set) var snippets: [String: String] = [:]
    /// Where inside a file the match is: the page, second or line.
    @Published private(set) var moments: [String: LibraryHit] = [:]
    @Published private(set) var scanning = false
    private(set) var texts: [String: String] = [:]

    /// The command bar handles "?" and terminal input itself, so no file search runs for them.
    var isQuick = false
    private var all: [FileRecord] = []
    private var recordsVersion = 0
    /// Only touched on `queue`, rebuilt when the records change.
    private var pathCache: (version: Int, paths: Set<String>) = (-1, [])

    /// Bumped on every change to the search. Background work compares against it and quits when stale.
    private let generation = Locked(0)
    private var batching = false
    /// Files trashed from the app. The name index and Spotlight can lag behind, so hide them here.
    private var trashed: Set<String> = []
    private var shownQuery = ""
    private var lastSearch = ""
    /// The search the person has finished with: it isn't run again until something about it changes.
    private var settled: String?
    private var foundWatch: AnyCancellable?
    private var autoSelected: Set<String> = []

    private let queue = DispatchQueue(label: "origin.search", qos: .userInitiated)
    private let names = DispatchQueue(label: "origin.names.search", qos: .userInitiated)
    private let slow = DispatchQueue(label: "origin.slow", qos: .utility, attributes: .concurrent)
    private var recordsWatch: AnyCancellable?
    private var textWatch: AnyCancellable?
    private var indexWatch: AnyCancellable?

    init(index: SourceIndex) {
        NameIndex.shared.refresh()
        foundWatch = NotificationCenter.default.publisher(for: .originFound).sink { [weak self] _ in self?.settle() }
        indexWatch = IndexStatus.shared.$building.removeDuplicates().dropFirst().filter { !$0 }.sink { [weak self] _ in
            DispatchQueue.main.async { if self?.query.isEmpty == false { self?.recompute() } }
        }
        textWatch = index.$texts.sink { [weak self] texts in
            guard let self else { return }
            self.texts = texts
            // Screenshot text only matters to an open search.
            if !self.query.isEmpty { self.recompute() }
        }
        recordsWatch = index.$records.sink { [weak self] records in
            guard let self else { return }
            self.all = records
            self.recordsVersion += 1
            self.recompute()
        }
    }

    /// Stops looking, keeping what is listed. Used when the person has found their file.
    func settle() {
        guard !query.isEmpty else { return }
        settled = lastSearch
        // Anything still running for the old number gives up.
        generation.set(generation.get() + 1)
        if scanning { scanning = false }
    }

    /// Results found while one search runs. Handed from stage to stage, never used by two at once.
    private final class Hits {
        var found: [FileRecord]
        var known: Set<String>
        var lines: [String: String] = [:]
        var rank: [String: Double] = [:]
        init(found: [FileRecord], known: Set<String>) { self.found = found; self.known = known }
    }

    /// The sidebar narrows with the search and filters but ignores the chosen site,
    /// so you can always see where else a match lives.
    private func recompute() {
        guard !batching else { return }
        let ticket = generation.get() + 1
        generation.set(ticket)
        let counter = generation
        let alive: () -> Bool = { counter.get() == ticket }

        let typed = query.trimmingCharacters(in: .whitespaces)
        if isQuick, typed.hasPrefix("?") || (Shell.enabled && Shell.shared.typed(typed) != nil) {
            results = []; total = 0; capped = false; snippets = [:]; moments = [:]; scanning = false; lastSearch = ""
            return
        }

        if nearMiss { nearMiss = false }
        if recallNote != nil { recallNote = nil }
        if query.hasPrefix("/") || query.hasPrefix("~") {
            browse(query, sort: sort, minSize: minSize, ticket: ticket)
            return
        }

        if let clue = Recall.parse(query) {
            recall(clue, ticket: ticket, alive: alive)
            return
        }

        let all = self.all
        let version = self.recordsVersion
        let (query, site, category, range, inside, sort, minSize) = (self.query, self.site, self.category, self.range, self.inside, self.sort, self.minSize)
        let texts = self.texts
        let (manual, literal) = (self.manual, self.literal)
        let effective = manual.isEmpty && !literal ? Plain.applied(query) ?? query : query
        let (text, parsedKeep) = Query.parse(effective)
        let keep: (FileRecord) -> Bool = { parsedKeep($0) && (manual.isEmpty || manual.contains($0.ext)) }
        let chosen = manual.sorted().map { "." + $0 }
        let words = text.isEmpty && !manual.isEmpty ? chosen : Finder.tokens(text.isEmpty ? Query.hint(effective) : text)
        let searchesMore = site == nil && !words.isEmpty

        // Same search again (a file arrived, screenshot text was read): keep the current list on
        // screen until the new one is complete, instead of shrinking it and growing it again.
        let search = [query, site ?? "", category.rawValue, range.rawValue, "\(inside)", "\(literal)", chosen.joined(), sort.rawValue, "\(minSize)"].joined(separator: "\u{1}")
        // The file was already found: something arriving in the background doesn't start the hunt again.
        if search == settled { return }
        settled = nil
        let refresh = search == lastSearch && !results.isEmpty && searchesMore
        lastSearch = search

        if !refresh {
            capped = false
            if !snippets.isEmpty { snippets = [:] }
            if !moments.isEmpty { moments = [:] }
            if scanning != searchesMore { scanning = searchesMore }
        }

        queue.async { [weak self] in
            guard let self, alive() else { return }
            let base = Finder.filter(all, query: text, site: nil, category: category, range: range, texts: texts).filter(keep)
            let sites = Finder.sites(base)
            let results = site.map { s in base.filter { $0.source.site == s } } ?? base
            if !refresh && !(results.isEmpty && searchesMore) { self.show(results, sites: sites, query: effective, sort: sort, minSize: minSize, ticket: ticket) }
            guard searchesMore else { return }

            if self.pathCache.version != version {
                self.pathCache = (version, Set(all.map(\.path)))
            }
            let hits = Hits(found: results, known: self.pathCache.paths)
            let cutoff = range.cutoff() ?? .distantPast
            // The sidebar counts everything found so far, not only the files with a recorded origin.
            func counted() -> [Finder.SiteCount] { site == nil ? Finder.sites(hits.found) : sites }
            let add: ([String]) -> Void = { paths in
                if paths.count >= 5000 {
                    DispatchQueue.main.async { if ticket == self.generation.get() { self.capped = true } }
                }
                let fresh = paths.filter { !Ranking.isJunk($0) && hits.known.insert($0).inserted }.map(Spotlight.record)
                hits.found += fresh.filter { category.matches($0.ext) && $0.added >= cutoff && keep($0) }
                if !refresh { self.show(hits.found, rank: hits.rank, sites: counted(), query: effective, sort: sort, minSize: minSize, ticket: ticket) }
            }

            // Only a kind was typed ("videos"), so there are no words to look for.
            let kindOnly = text.isEmpty && !manual.isEmpty ? chosen : text.isEmpty ? Query.hint(effective).dropFirst().split(separator: ",").map { "." + $0 } : []

            // Nothing has every word: show what comes closest, and say so.
            func closest() {
                guard hits.found.isEmpty, !text.isEmpty, alive() else { return }
                let typed = Finder.tokens(text)
                let kinds = manual.isEmpty ? Query.hint(effective).dropFirst().split(separator: ",").map { "." + $0 } : chosen
                // Without a kind, look at names that start the way a typed word does.
                let probes = kinds.isEmpty ? typed.filter { $0.count >= 4 }.map { String($0.prefix(3)) } : kinds
                var pool: [String: FileRecord] = [:]
                for probe in probes {
                    for path in NameIndex.shared.search([Fuzzy.key(probe)], limit: 3000, alive: alive) where !Ranking.isJunk(path) {
                        pool[path] = Spotlight.record(path)
                    }
                }
                for record in all { pool[record.path] = record }
                let fits = pool.values.filter { category.matches($0.ext) && $0.added >= cutoff && keep($0) }
                let scored = fits.map { record -> (FileRecord, Int) in
                    let name = record.name.lowercased()
                    let parts = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                    let matched = typed.filter { word in
                        name.contains(word) || word.count >= 4 && parts.contains { Kinds.distance(word, $0) <= (word.count >= 8 ? 2 : 1) }
                    }
                    return (record, matched.count)
                }
                let most = scored.map(\.1).max() ?? 0
                // With a kind but no matching word, the files of that kind are still the useful answer.
                guard most > 0 || !kinds.isEmpty else { return }
                hits.found = Array(scored.filter { $0.1 == most }.map(\.0).sorted { $0.added > $1.added }.prefix(100))
                guard !hits.found.isEmpty else { return }
                DispatchQueue.main.async {
                    guard ticket == self.generation.get() else { return }
                    self.recallNote = most > 0 ? "No exact match. Closest files:" : "No file has those words. Newest of that kind:"
                }
                self.show(hits.found, sites: counted(), query: effective, sort: sort, minSize: minSize, ticket: ticket)
            }

            // 1. Names, from memory: immediate.
            self.names.async {
                guard alive() else { return }
                if kindOnly.isEmpty {
                    add(NameIndex.shared.search(words.map(Fuzzy.key), limit: 5000, alive: alive))
                    // Ask for each picked type too, so the cap above cannot crowd it out.
                    add(chosen.flatMap { NameIndex.shared.search((words + [$0]).map(Fuzzy.key), limit: 1000, alive: alive) })
                }
                else { add(kindOnly.flatMap { NameIndex.shared.search([Fuzzy.key($0)], limit: 1000, alive: alive) }) }

                // 2. Pages, pictures, speech and meaning, from the content index.
                let matches = inside && Indexer.on && kindOnly.isEmpty ? Library.shared.search(words, phrase: text.isEmpty ? Query.hint(effective) : text, alive: alive) : []
                if alive(), !matches.isEmpty {
                    var spots: [String: LibraryHit] = [:]
                    for match in matches where spots[match.path] == nil { spots[match.path] = match }
                    hits.lines = spots.mapValues(\.summary)
                    hits.rank = spots.mapValues(\.rank)
                    let lines = hits.lines
                    DispatchQueue.main.async {
                        guard ticket == self.generation.get() else { return }
                        self.moments = spots
                        self.snippets = lines
                    }
                    let shownNow = Set(hits.found.map(\.path))
                    // Downloads are already "known" by origin, so add the ones only their contents matched.
                    let recorded = Dictionary(all.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
                    var extra: [FileRecord] = []
                    for match in matches {
                        let path = match.path
                        if shownNow.contains(path) || !FileManager.default.fileExists(atPath: path) { continue }
                        if let record = recorded[path] { extra.append(record) }
                        else if hits.known.insert(path).inserted { extra.append(Spotlight.record(path)) }
                    }
                    hits.found += extra.filter { category.matches($0.ext) && $0.added >= cutoff && keep($0) }
                    if !refresh { self.show(hits.found, rank: hits.rank, sites: counted(), query: effective, sort: sort, minSize: minSize, ticket: ticket) }
                }

                // 3. Contents Spotlight has indexed, once typing pauses.
                self.slow.asyncAfter(deadline: .now() + 0.25) {
                    guard alive() else { return }
                    if kindOnly.isEmpty { add(Spotlight.search(words)) }
                    // 4. Reading every file is slow, so only when asked.
                    guard alive() else { return }
                    guard inside, kindOnly.isEmpty, words.contains(where: { $0.count >= 3 }) else {
                        if refresh { self.show(hits.found, rank: hits.rank, sites: counted(), query: effective, sort: sort, minSize: minSize, ticket: ticket) }
                        closest()
                        self.finish(ticket)
                        return
                    }
                    var lines: [String: String] = hits.lines
                    var last = Date.distantPast
                    func publish(done: Bool) {
                        if refresh && !done { return }
                        let snapshot = lines
                        DispatchQueue.main.async {
                            guard ticket == self.generation.get() else { return }
                            self.snippets = snapshot
                            if snapshot.count >= 5000 { self.capped = true }
                            self.scanning = !done
                        }
                        self.show(hits.found, rank: hits.rank, sites: counted(), query: effective, sort: sort, minSize: minSize, ticket: ticket)
                    }
                    DeepSearch.run(words, skip: hits.known, alive: alive) { record, line in
                        if let record, keep(record),
                           !Finder.filter([record], query: "", site: nil, category: category, range: range).isEmpty {
                            hits.found.append(record)
                            lines[record.path] = line
                        }
                        if Date().timeIntervalSince(last) > 0.5 { publish(done: false); last = Date() }
                        return lines.count < 5000
                    }
                    publish(done: true)
                    closest()
                    Memory.used()
                }
            }
        }
    }

    private func recall(_ clue: Recall.Clue, ticket: Int, alive: @escaping () -> Bool) {
        let (all, texts, query, site, category, range, sort, minSize) = (self.all, self.texts, self.query, self.site, self.category, self.range, self.sort, self.minSize)
        let search = ["recall", query, site ?? "", category.rawValue, range.rawValue, "\(sort.rawValue)", "\(minSize)"].joined(separator: "\u{1}")
        if search == settled { return }
        settled = nil
        capped = false
        // Same search again (a file arrived): keep the list on screen until the new one is ready.
        moments = [:]
        if search != lastSearch { snippets = [:]; results = []; total = 0; scanning = true }
        lastSearch = search
        // Reading files is slow, so wait for typing to pause.
        slow.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, alive() else { return }
            let found = Recall.find(clue, records: all, texts: texts, alive: alive)
            guard alive() else { return }
            let files = Finder.filter(found.files, query: "", site: nil, category: category, range: range)
            DispatchQueue.main.async {
                guard ticket == self.generation.get() else { return }
                self.snippets = found.why
                self.recallNote = found.note
            }
            let shown = site.map { s in files.filter { $0.source.site == s } } ?? files
            self.show(shown, sites: Finder.sites(files), query: query, sort: sort, minSize: minSize, ticket: ticket)
            self.finish(ticket)
        }
    }

    private func finish(_ ticket: Int) {
        DispatchQueue.main.async {
            if ticket == self.generation.get(), self.scanning { self.scanning = false }
        }
    }

    /// A typed path lists that folder. An unfinished last part narrows the list.
    private func browse(_ query: String, sort: ResultSort, minSize: Int64, ticket: Int) {
        lastSearch = ""; settled = nil; scanning = false; capped = false; snippets = [:]; moments = [:]
        let sites = self.sites
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var folder = (query as NSString).expandingTildeInPath
            var part = ""
            var isFolder: ObjCBool = false
            if !(fm.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue) {
                part = (folder as NSString).lastPathComponent
                folder = (folder as NSString).deletingLastPathComponent
            }
            let names = ((try? fm.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { (part.hasPrefix(".") || !$0.hasPrefix(".")) && (part.isEmpty || $0.localizedCaseInsensitiveContains(part)) }
                .sorted { a, b in
                    let x = a.lowercased().hasPrefix(part.lowercased()), y = b.lowercased().hasPrefix(part.lowercased())
                    return x != y ? x : a.localizedStandardCompare(b) == .orderedAscending
                }
            var paths = names.prefix(1000).map { (folder as NSString).appendingPathComponent($0) }
            var close = false
            // Nothing by that name directly in the folder, so look everywhere.
            if paths.isEmpty, !part.isEmpty {
                let wanted = folder.lowercased().split(separator: "/").map(String.init)
                let alive = { self.generation.get() == ticket }
                let hits = NameIndex.shared.search([Fuzzy.key(part)], limit: 100_000, alive: alive)
                paths = hits.filter { path in
                    var next = 0
                    for piece in path.lowercased().split(separator: "/").dropLast() where next < wanted.count && wanted[next] == piece {
                        next += 1
                    }
                    return next == wanted.count
                }
                .prefix(300).map { $0 }
                if paths.isEmpty {
                    var candidates = Array(hits.prefix(3000))
                    // A misspelt file name: try its first few letters.
                    if candidates.isEmpty, part.count > 3 {
                        candidates = NameIndex.shared.search([Fuzzy.key(String(part.prefix(3)))], limit: 3000, alive: alive)
                    }
                    paths = Array(Self.nearest(candidates, to: wanted).prefix(50))
                    close = !paths.isEmpty
                }
            }
            let records = paths.map { path -> FileRecord in
                let name = (path as NSString).lastPathComponent
                var directory: ObjCBool = false
                _ = fm.fileExists(atPath: path, isDirectory: &directory)
                let made = Spotlight.record(path)
                guard directory.boolValue else { return made }
                let source = Source(kind: .local, downloadURL: nil, pageURL: nil, site: made.source.site, searchText: "folder")
                return FileRecord(path: path, name: name, size: 0, added: made.added, source: source)
            }
            self.show(records, sites: sites, query: "", sort: sort, minSize: minSize, ticket: ticket)
            DispatchQueue.main.async { if ticket == self.generation.get() { self.nearMiss = close } }
        }
    }

    /// Orders paths by how nearly their folders spell the ones typed.
    private static func nearest(_ paths: [String], to wanted: [String]) -> [String] {
        func distance(_ a: [Character], _ b: [Character]) -> Int {
            guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
            var row = Array(0...b.count)
            for (i, x) in a.enumerated() {
                var diagonal = row[0]
                row[0] = i + 1
                for (j, y) in b.enumerated() {
                    let above = row[j + 1]
                    row[j + 1] = min(above + 1, row[j] + 1, diagonal + (x == y ? 0 : 1))
                    diagonal = above
                }
            }
            return row[b.count]
        }
        let typed = wanted.map { (word: $0, letters: Array($0)) }
        var known: [String: Int] = [:]
        let scored = paths.enumerated().map { index, path -> (Int, Int, String) in
            let folders = path.lowercased().split(separator: "/").dropLast().map(String.init)
            let score = typed.reduce(0) { total, want in
                total + (folders.map { folder -> Int in
                    let key = want.word + "/" + folder
                    if let hit = known[key] { return hit }
                    let d = distance(want.letters, Array(folder))
                    known[key] = d
                    return d
                }.min() ?? want.letters.count)
            }
            return (score, index, path)
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
    }

    private func show(_ found: [FileRecord], rank: [String: Double] = [:], sites: [Finder.SiteCount], query: String, sort: ResultSort, minSize: Int64, ticket: Int) {
        let hidden = SourceIndex.excluded
        let types = manualBox.get()
        let unranked = minSize == 0 && hidden.isEmpty && types.isEmpty ? found : found.filter { record in
            (types.isEmpty || types.contains(record.ext)) && record.size >= minSize && !SourceIndex.isExcluded(record.path, hidden)
        }
        let top = Array(sort.apply(Ranking.sort(unranked, query: query, contents: rank)).prefix(300))
        let count = Set(unranked.map(\.id)).count
        DispatchQueue.main.async {
            guard ticket == self.generation.get() else { return }
            if self.sites != sites { self.sites = sites }
            // Two rows with one id can bring the table down.
            var ids = Set<String>()
            var visible = top.filter { ids.insert($0.id).inserted }
            if !self.trashed.isEmpty {
                // "Put Back" brings a file back, so only hide it while it is really gone.
                visible.removeAll { self.trashed.contains($0.path) && !FileManager.default.fileExists(atPath: $0.path) }
            }
            if self.results != visible { self.results = visible }
            // Trashed files among the shown rows are not counted.
            let total = count - (Set(top.map(\.id)).count - visible.count)
            if self.total != total { self.total = total }
            let kept = self.selection.intersection(visible.map(\.id))
            // Follow the best match until the person picks a file themselves.
            if query != self.shownQuery || kept.isEmpty || self.selection == self.autoSelected {
                let first = Set(visible.prefix(1).map(\.id))
                if self.selection != first { self.selection = first }
                self.autoSelected = first
            } else if self.selection != kept {
                self.selection = kept
            }
            self.shownQuery = query
        }
    }

    func remove(_ paths: [String]) {
        trashed.formUnion(paths)
        let gone = Set(paths)
        let before = results.count
        let at = results.firstIndex { gone.contains($0.path) } ?? 0
        results.removeAll { gone.contains($0.path) }
        total = max(0, total - (before - results.count))
        if let shown = preview, gone.contains(shown.path) { preview = nil }
        // Something else was removed: the selection stays where it is.
        let kept = selection.intersection(results.map(\.id))
        if !kept.isEmpty { selection = kept }
        else { selection = results.isEmpty ? [] : [results[min(at, results.count - 1)].id] }
    }

    func move(_ step: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { selection.contains($0.id) } ?? -1
        selection = [results[min(max(current + step, 0), results.count - 1)].id]
    }

    var selectedRecords: [FileRecord] {
        results.filter { selection.contains($0.id) }
    }

    func reset() {
        batching = true
        query = ""
        site = nil
        category = .all
        manual = []
        literal = false
        range = .any
        selection = []
        batching = false
        recompute()
    }
}

/// Asks the index Spotlight already keeps, so the whole Mac costs Origin no extra index in memory.
enum Spotlight {
    static func search(_ words: [String]) -> [String] {
        // Letters, digits and a few name characters only: anything else is query syntax to Spotlight.
        let clean = words.map { $0.filter { $0.isLetter || $0.isNumber || "-_@.".contains($0) } }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return [] }
        let paths = run(clean.map { word in
            // "main." still finds main.swift by name; the contents clause drops the trailing dot.
            let content = word.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let name = "kMDItemFSName == \"*\(word)*\"cd"
            return content.isEmpty ? "(\(name))" : "(\(name) || kMDItemTextContent == \"\(content)*\"cdw)"
        })
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    static func record(_ path: String) -> FileRecord {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let source = Source(kind: .local, downloadURL: nil, pageURL: nil,
                            site: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                            searchText: "")
        return FileRecord(path: path, name: url.lastPathComponent, size: Int64(values?.fileSize ?? 0),
                          added: values?.contentModificationDate ?? .distantPast, source: source)
    }

    private static func run(_ clauses: [String]) -> [String] {
        guard let query = MDQueryCreate(nil, clauses.joined(separator: " && ") as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [kMDQueryScopeComputer as Any] as CFArray, 0)
        MDQuerySetMaxCount(query, 5000)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(query)).compactMap { i in
            guard let raw = MDQueryGetResultAtIndex(query, i) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            return MDItemCopyAttribute(item, kMDItemPath) as? String
        }
    }
}

enum FullDiskAccess {
    /// Only an app with Full Disk Access can open the privacy database.
    static var granted: Bool {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        if FileHandle(forReadingAtPath: path) != nil { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Library/Safari")) != nil
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum DeepSearch {
    /// Extensions that are never text, so they are not even opened.
    private static let binary: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "bmp", "icns", "psd", "ai", "raw", "dng",
        "mp3", "m4a", "wav", "aac", "flac", "aif", "aiff", "caf", "ogg", "opus", "m4b", "mp4", "mov", "m4v", "mkv", "avi", "webm",
        "dmg", "pkg", "rar", "7z", "iso", "xz", "bz2",
        "xls", "ppt", "pages", "numbers", "key",
        "dylib", "so", "o", "a", "class", "jar", "pyc", "ttf", "otf", "woff", "woff2", "car",
    ]

    /// `report` gets every match (and nil now and then as a heartbeat); returning false stops the walk.
    static func run(_ words: [String], skip: Set<String>, alive: () -> Bool,
                    report: (FileRecord?, String) -> Bool) {
        let home = NSHomeDirectory()
        var folders = [URL(fileURLWithPath: home), URL(fileURLWithPath: "/")]
        let later: Set<String> = ["node_modules", "Library", ".Trash", "venv", ".venv"]
        let never: Set<String> = [home, "/System", "/Volumes", "/dev", "/private", "/cores", "/.Spotlight-V100", "/.fseventsd"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey,
                                         .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        var next = 0, seen = 0
        while next < folders.count {
            let root = folders[next]
            next += 1
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                              options: [.skipsPackageDescendants]) else { continue }
            var stopped = false
            // One pool per item: this walk covers every file on the Mac.
            while !stopped, autoreleasepool(invoking: { () -> Bool in
                guard let url = walker.nextObject() as? URL else { return false }
                seen += 1
                if seen % 100 == 0, !alive() || !report(nil, "") { stopped = true; return false }
                guard let v = try? url.resourceValues(forKeys: keys) else { return true }
                let name = url.lastPathComponent
                if v.isDirectory == true {
                    if name == ".git" || never.contains(url.path) { walker.skipDescendants() }
                    else if later.contains(name) { folders.append(url); walker.skipDescendants() }
                    return true
                }
                // Skip pipes, huge files, known binaries and iCloud files that reading would download.
                guard v.isRegularFile == true, let size = v.fileSize, size > 0, size < (TextReader.documents.contains(url.pathExtension.lowercased()) ? 30_000_000 : 4_000_000),
                      v.ubiquitousItemDownloadingStatus != .notDownloaded, !skip.contains(url.path),
                      !binary.contains(url.pathExtension.lowercased()) else { return true }
                let line: String? = autoreleasepool { guard let data = TextReader.data(url) else { return nil }
                    return match(data, url, words) ?? TextReader.loose(data, words) }
                guard let line else { return true }
                let source = Source(kind: .local, downloadURL: nil, pageURL: nil,
                                    site: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                                    searchText: "")
                let record = FileRecord(path: url.path, name: name, size: Int64(size),
                                        added: v.contentModificationDate ?? .distantPast, source: source)
                if !report(record, line) { stopped = true; return false }
                return true
            }) {}
            if stopped { return }
        }
    }

    /// The first matching line if every word is in the text or file name; nil for binaries.
    /// The file is read into memory, never memory-mapped: a mapped file that shrinks while we read it
    /// kills the whole app with SIGBUS, and this walk touches logs and databases that change constantly.
    private static func match(_ blob: Data, _ url: URL, _ words: [String]) -> String? {
        var data = blob
        guard !data.isEmpty,
              !data.prefix(4096).contains(0) else { return nil }
        let count = data.count
        data.append(0)
        let name = url.lastPathComponent.lowercased()
        return data.withUnsafeBytes { raw -> String? in
            guard let start0 = raw.baseAddress else { return nil }
            let base = start0.assumingMemoryBound(to: CChar.self)
            var first: Int?
            for word in words {
                if let hit = strcasestr(base, word) {
                    if first == nil { first = base.distance(to: UnsafePointer(hit)) }
                } else if !name.contains(word) {
                    return nil
                }
            }
            guard let at = first else { return nil }
            var start = at
            while start > 0, at - start < 40, raw[start - 1] != 10 { start -= 1 }
            var end = at
            while end < count, end - at < 80, raw[end] != 10 { end += 1 }
            return String(decoding: raw[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
    }
}

/// Every file name on the Mac, held in memory so typing never touches the disk.
/// Names and paths live in two flat byte buffers, so a search is a few `memmem` calls instead of
/// walking millions of small objects.
final class IndexStatus: ObservableObject {
    static let shared = IndexStatus()
    @Published var building = false
    /// The folder being listed.
    @Published var current = ""
}

final class NameIndex {
    static let shared = NameIndex()

    private struct Snapshot {
        var names: [UInt8] = []       // folded file names, each followed by "\n"
        var nameStart: [Int] = []
        var leaves: [UInt8] = []      // real file names, back to back
        var leafStart: [UInt32] = []
        var parent: [UInt32] = []     // index into dirs
        var dirs: [String] = []       // each folder once, not once per file
        var dirLength: [UInt32] = []
        var count: Int { nameStart.count }

        func nameRange(_ i: Int) -> Range<Int> {
            nameStart[i]..<((i + 1 < nameStart.count ? nameStart[i + 1] : names.count) - 1)
        }
        private func leaf(_ i: Int) -> Range<Int> {
            Int(leafStart[i])..<(i + 1 < leafStart.count ? Int(leafStart[i + 1]) : leaves.count)
        }
        func pathLength(_ i: Int) -> Int { Int(dirLength[Int(parent[i])]) + 1 + leaf(i).count }
        func path(_ i: Int) -> String {
            dirs[Int(parent[i])] + "/" + String(decoding: leaves[leaf(i)], as: UTF8.self)
        }
    }

    private var snapshot = Snapshot()
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "origin.names", qos: .utility)
    private var built = Date.distantPast

    /// Local volumes that aren't built in: USB sticks, external disks, SD cards.
    private static var externalDrives: [String] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [])
            .filter {
                let values = try? $0.resourceValues(forKeys: Set(keys))
                return $0.path.hasPrefix("/Volumes/") && values?.volumeIsLocal == true && values?.volumeIsInternal != true
            }
            .map(\.path)
    }

    /// Plugging or unplugging a drive rebuilds the index straight away.
    private init() {
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            _ = center.addObserver(forName: event, object: nil, queue: nil) { [weak self] _ in
                self?.refresh(force: true)
            }
        }
    }

    func refresh(force: Bool = false) {
        guard Onboarding.completed else { return }
        queue.async { [self] in
            if force, built != .distantPast { built = Date(timeIntervalSince1970: 0) }
            guard Date().timeIntervalSince(built) > 600 else { return }
            DispatchQueue.main.async { IndexStatus.shared.building = true }
            defer { DispatchQueue.main.async { IndexStatus.shared.building = false } }
            let first = built == .distantPast
            var fresh = Snapshot()
            var folders: [String: UInt32] = [:]
            var shown = Date.distantPast
            let skip: Set<String> = [".git", "node_modules", "Caches", "__pycache__", "DerivedData", ".Trash"]
            let whole = Indexer.wholeMac
            let roots = whole ? ["/"] : [NSHomeDirectory(), "/Applications", "/Library", "/usr/local", "/opt"]
            for root in roots + Self.externalDrives {
                guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                                  includingPropertiesForKeys: nil,
                                                                  options: whole ? [] : [.skipsPackageDescendants]) else { continue }
                // One pool per item: otherwise millions of temporary URLs pile up until the walk ends.
                while autoreleasepool(invoking: { () -> Bool in
                    guard let url = walker.nextObject() as? URL else { return false }
                    let name = url.lastPathComponent
                    if whole ? Indexer.blocked(url.path) : skip.contains(name) { walker.skipDescendants(); return true }
                    let path = url.path
                    if path.utf8.contains(10) { return true }
                    if Date().timeIntervalSince(shown) > 0.3 {
                        shown = Date()
                        let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
                        DispatchQueue.main.async { IndexStatus.shared.current = folder }
                    }
                    fresh.nameStart.append(fresh.names.count)
                    fresh.names.append(contentsOf: Fuzzy.key(name))
                    fresh.names.append(10)
                    let folder = (path as NSString).deletingLastPathComponent
                    let id = folders[folder] ?? UInt32(fresh.dirs.count)
                    if folders[folder] == nil {
                        folders[folder] = id
                        fresh.dirs.append(folder)
                        fresh.dirLength.append(UInt32(folder.utf8.count))
                    }
                    fresh.parent.append(id)
                    fresh.leafStart.append(UInt32(fresh.leaves.count))
                    fresh.leaves.append(contentsOf: name.utf8)
                    // Make the first pass searchable while it is still running.
                    if first, fresh.count % 250_000 == 0 { store(fresh) }
                    return true
                }) {}
            }
            store(fresh)
            built = Date()
            // Give the pages freed by the walk and the old index back to the system.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { _ = malloc_zone_pressure_relief(nil, 0) }
        }
    }

    private func store(_ new: Snapshot) {
        lock.lock(); snapshot = new; lock.unlock()
    }

    /// `words` are already folded with `Fuzzy.key`. `alive` is polled so a stale search stops early.
    func search(_ words: [[UInt8]], limit: Int = 200, alive: () -> Bool) -> [String] {
        lock.lock(); let s = snapshot; lock.unlock()
        guard s.count > 0, !words.isEmpty, words.allSatisfy({ !$0.isEmpty }),
              words.reduce(0, { $0 + $1.count }) >= 2 else { return [] }

        var hits = literal(words, in: s, alive: alive)
        // Loose matches only help when nothing contains the words as typed.
        if hits.isEmpty, alive(), words.contains(where: { $0.count >= 3 }) {
            hits = fuzzy(words, in: s, alive: alive)
        }
        guard alive() else { return [] }
        hits.sort {
            $0.score != $1.score ? $0.score > $1.score : s.pathLength($0.index) < s.pathLength($1.index)
        }
        return hits.prefix(limit).map { s.path($0.index) }
    }

    private func literal(_ words: [[UInt8]], in s: Snapshot, alive: () -> Bool) -> [(score: Int, index: Int)] {
        var out: [(score: Int, index: Int)] = []
        guard let anchor = words.max(by: { $0.count < $1.count }) else { return out }
        s.names.withUnsafeBufferPointer { blob in
            guard let base = blob.baseAddress else { return }
            let raw = UnsafeRawPointer(base)
            var offset = 0
            var checked = 0
            while offset < blob.count, out.count < 100_000 {
                checked += 1
                if checked % 2048 == 0, !alive() { return }
                let found: UnsafeMutableRawPointer? = anchor.withUnsafeBufferPointer { needle in
                    memmem(raw + offset, blob.count - offset, needle.baseAddress!, needle.count)
                }
                guard let hit = found else { return }
                let at = raw.distance(to: UnsafeRawPointer(hit))
                let i = Self.entry(at: at, in: s.nameStart)
                let range = s.nameRange(i)
                offset = range.upperBound + 1
                let name = UnsafeBufferPointer(rebasing: blob[range])
                var total = 0
                for word in words {
                    guard let score = Fuzzy.score(word, in: name), score >= 80 else { total = -1; break }
                    total += score
                }
                if total >= 0 { out.append((total, i)) }
            }
        }
        return out
    }

    private func fuzzy(_ words: [[UInt8]], in s: Snapshot, alive: () -> Bool) -> [(score: Int, index: Int)] {
        var merged: [(score: Int, index: Int)] = []
        let merge = NSLock()
        let parts = 8
        let total = s.count
        s.names.withUnsafeBufferPointer { blob in
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var mine: [(score: Int, index: Int)] = []
                var i = part
                var steps = 0
                next: while i < total {
                    steps += 1
                    if steps % 4096 == 0, !alive() { break }
                    let name = UnsafeBufferPointer(rebasing: blob[s.nameRange(i)])
                    var sum = 0
                    for word in words {
                        guard let score = Fuzzy.score(word, in: name) else { i += parts; continue next }
                        sum += score
                    }
                    mine.append((sum, i))
                    i += parts
                }
                merge.lock(); merged += mine; merge.unlock()
            }
        }
        return merged
    }

    /// Index of the entry whose name contains byte `offset`.
    private static func entry(at offset: Int, in starts: [Int]) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

enum Ranking {
    static func isJunk(_ path: String) -> Bool {
        path.contains("/__pycache__/") || path.hasSuffix(".pyc") || path.hasSuffix(".o")
    }


    /// Exact name, then name starting with the query, then containing it, then the rest.
    /// Within a tier, your own files come before library and hidden folders.
    static func sort(_ records: [FileRecord], query: String, contents: [String: Double] = [:]) -> [FileRecord] {
        var words = Finder.tokens(Query.parse(query).text)
        // "buttons.png" is a full name match for "buttons photo".
        if words.count > 1 { words.removeAll { Library.pictureWords.contains($0.lowercased()) } }
        guard !words.isEmpty else { return records }
        let typed = Fuzzy.key(words.joined(separator: " "))
        let keys = words.map(Fuzzy.key)
        let hidden = ["/Library/", "/.", "/site-packages/", "/node_modules/"].map { Array($0.utf8) }
        func has(_ text: [UInt8], _ part: [UInt8]) -> Bool {
            text.withUnsafeBytes { t in part.withUnsafeBytes { p in
                memmem(t.baseAddress, t.count, p.baseAddress, p.count) != nil
            } }
        }
        return records.enumerated().map { index, record -> (Int, Int, FileRecord) in
            let name = record.nameKey
            var score = 0
            if name == typed { score = 1000 }
            else if name.starts(with: typed) { score = 800 }
            else if keys.allSatisfy({ has(name, $0) }) { score = 600 }
            let path = Array(record.path.utf8)
            let buried = hidden.contains { has(path, $0) }
            // A name match leads, with the contents breaking ties. Otherwise the contents decide.
            let inside = contents[record.path] ?? 0
            let total = score > 0 ? score + Int(inside / 10) : Int(inside)
            return (total - (buried ? 50 : 0), index, record)
        }
        .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        .map(\.2)
    }
}

/// Re-checks whenever you come back from System Settings.
final class AccessStatus: ObservableObject {
    @Published var granted = FullDiskAccess.granted
    private var watch: NSObjectProtocol?

    init() {
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            let now = FullDiskAccess.granted
            if self?.granted != now { self?.granted = now }
        }
    }

    deinit {
        if let watch { NotificationCenter.default.removeObserver(watch) }
    }

    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if error == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
}

/// ext:pdf   in:downloads   size:>10mb
enum Query {
    static func parse(_ query: String) -> (text: String, keep: (FileRecord) -> Bool) {
        var words: [String] = []
        var tests: [(FileRecord) -> Bool] = []
        for part in query.split(separator: " ").map(String.init) {
            let low = part.lowercased()
            if low.hasPrefix("ext:"), low.count > 4 {
                let exts = low.dropFirst(4).split(separator: ",").map(String.init)
                tests.append { exts.contains($0.ext) }
            } else if low.hasPrefix("in:"), low.count > 3 {
                let folder = String(low.dropFirst(3))
                tests.append { $0.path.lowercased().contains("/" + folder) }
            } else if low.hasPrefix("size:>") || low.hasPrefix("size:<") {
                var number = String(low.dropFirst(6)), unit = 1_000_000.0
                for (suffix, value) in [("kb", 1_000.0), ("mb", 1_000_000.0), ("gb", 1_000_000_000.0)] where number.hasSuffix(suffix) {
                    number.removeLast(2); unit = value
                }
                if let n = Double(number) {
                    let limit = n * unit, more = low.hasPrefix("size:>")
                    tests.append { more ? Double($0.size) > limit : Double($0.size) < limit }
                }
            } else if low.hasPrefix("modified:<") || low.hasPrefix("modified:>"), let days = Double(low.dropFirst(10).replacingOccurrences(of: "d", with: "")) {
                let edge = Date().addingTimeInterval(-days * 86_400), recent = low.hasPrefix("modified:<")
                tests.append { record in
                    guard let date = (try? FileManager.default.attributesOfItem(atPath: record.path))?[.modificationDate] as? Date else { return false }
                    return recent ? date > edge : date < edge
                }
            } else if low.hasPrefix("during:"), low.count > 7 {
                let times = Activity.shared.times(String(low.dropFirst(7)))
                tests.append { record in times.contains { abs($0.timeIntervalSince(record.added)) < 300 } }
            } else if low == "is:screenshot" {
                tests.append { $0.source.kind == .screenshot }
            } else if low.hasPrefix("on:") {
                let format = DateFormatter()
                format.dateFormat = "yyyy-MM-dd"
                let day = String(low.dropFirst(3))
                // A screenshot's name holds the day it was taken, even after it is moved or copied.
                tests.append { $0.source.kind == .screenshot && $0.name.range(of: "20\\d\\d-\\d\\d-\\d\\d", options: .regularExpression) != nil ? $0.name.contains(day) : format.string(from: $0.added).hasPrefix(day) }
                        } else {
                words.append(part.replacingOccurrences(of: "\"", with: ""))
            }
        }
        return (words.joined(separator: " "), { r in tests.allSatisfy { $0(r) } })
    }

    /// With only "ext:pdf" typed, search names for ".pdf".
    static func hint(_ query: String) -> String {
        query.split(separator: " ").first { $0.lowercased().hasPrefix("ext:") }.map { "." + $0.dropFirst(4) } ?? ""
    }
}

enum TextReader {
    static let documents: Set<String> = ["pdf", "rtf", "doc", "docx", "odt", "pptx", "xlsx",
                                        "sqlite", "sqlite3", "db", "plist", "zip", "tar", "gz", "tgz", "json", "log"]

    /// Plain text for documents, the raw bytes for everything else.
    static func data(_ url: URL) -> Data? {
        switch url.pathExtension.lowercased() {
        case "pdf": return Deep.pdf(url)
        case let ext where Deep.formats.contains(ext) && ext != "json" && ext != "log": return Deep.data(url)
        case "rtf", "doc", "docx", "odt":
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil)).map { Data($0.string.utf8) }
        case "pptx": return unzip(url, "ppt/slides/*.xml")
        case "xlsx": return unzip(url, "xl/sharedStrings.xml")
        default:
            // Read, never mapped: a mapped file that shrinks would crash the app.
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return try? handle.readToEnd()
        }
    }

    private static func unzip(_ url: URL, _ part: String) -> Data? {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = ["-p", url.path, part]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Data(xml.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression).utf8)
    }

    /// Typo-tolerant: each word of 4+ letters may be one letter off.
    static func loose(_ data: Data, _ words: [String]) -> String? {
        guard data.count < 300_000, words.allSatisfy({ $0.count >= 4 }), !data.prefix(4096).contains(0) else { return nil }
        let tokens = Set(String(decoding: data, as: UTF8.self).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var found: [String] = []
        for word in words.map({ $0.lowercased() }) {
            guard let hit = tokens.first(where: { close(Array(word), Array($0)) }) else { return nil }
            found.append(hit)
        }
        return "Close match: " + found.joined(separator: ", ")
    }

    private static func close(_ a: [Character], _ b: [Character]) -> Bool {
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        var j = 0
        while j < min(a.count, b.count) - i, a[a.count - 1 - j] == b[b.count - 1 - j] { j += 1 }
        let left = max(a.count, b.count) - i - j
        return left <= 1 || (a.count == b.count && left == 2 && a[i] == b[i + 1] && a[i + 1] == b[i])
    }
}

/// "Describe the file" search, run by a small model on this Mac.
final class Ask: ObservableObject {
    static let shared = Ask()
    @Published var results: [FileRecord] = []
    @Published var status = "Return to search by description"
    private(set) var asked = ""

    private static let filler: Set<String> = ["the", "and", "for", "with", "that", "this", "from", "file", "files", "was", "about", "some",
        "one", "find", "where", "which", "have", "had", "got", "sent", "downloaded", "keywords", "search", "are", "can", "you", "its"]

    private static func split(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 && !filler.contains($0) }
    }

    /// Call on the main thread.
    func run(_ text: String) {
        if asked == text && status == "Thinking…" { return }
        asked = text; results = []; status = "Thinking…"
        // Where each file came from, and the text read from screenshots. Spotlight knows neither.
        let records = AppController.shared.index.records
        let texts = AppController.shared.index.texts
        Task.detached {
            let keywords = await Ask.reply("Give up to 6 single search keywords, including synonyms, for finding this file. Comma separated, nothing else: \(text)")
            // The person's own words first and counted double, then the model's.
            let own = Set(Ask.split(text))
            var seen = Set<String>()
            let words = (Ask.split(text) + Ask.split(keywords ?? "")).filter { seen.insert($0).inserted }.prefix(12)
            var score: [String: Int] = [:]
            var known: [String: FileRecord] = [:]
            for word in words {
                let weight = own.contains(word) ? 2 : 1
                for path in Spotlight.search([word]) where !Ranking.isJunk(path) {
                    let inName = (path as NSString).lastPathComponent.lowercased().contains(word)
                    score[path, default: 0] += weight * (inName ? 3 : 1)
                }
                for r in records {
                    let about = "\(r.name) \(r.source.site) \(r.source.searchText) \(texts[r.path] ?? "")".lowercased()
                    if about.contains(word) { score[r.path, default: 0] += weight * 3; known[r.path] = r }
                }
            }
            let found = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(20).map { known[$0.key] ?? Spotlight.record($0.key) }
            var answer: String?
            if keywords != nil && !found.isEmpty {
                let list = found.enumerated().map { i, file in
                    "\(i). \(file.name) (from \(file.source.site), \(file.added.formatted(date: .abbreviated, time: .omitted))): \(Ask.preview(file, texts))"
                }.joined(separator: "\n")
                answer = await Ask.reply("A person wants: \(text)\nFiles:\n\(list)\nReply with only the numbers of the best matches, best first, comma separated.")
            }
            var used = Set<Int>()
            let picks = (answer ?? "").split { !$0.isNumber }.compactMap { Int($0) }.filter { found.indices.contains($0) && used.insert($0).inserted }
            // The model's picks go first. The rest stay below, in case it chose badly.
            let final = picks.map { found[$0] } + found.indices.filter { !used.contains($0) }.map { found[$0] }
            await MainActor.run {
                guard self.asked == text else { return }
                self.results = final
                self.status = final.isEmpty ? "Nothing found. Try other words." : keywords == nil ? "No local model found: showing keyword matches" : "Best matches first"
            }
        }
    }

    /// The first readable characters, so the model is not fed the bytes of an image or archive.
    private static func preview(_ file: FileRecord, _ texts: [String: String]) -> String {
        if let text = texts[file.path] { return String(text.prefix(200)) }
        let limit: Int64 = TextReader.documents.contains(file.ext) ? 30_000_000 : 4_000_000
        guard file.size < limit, let data = TextReader.data(URL(fileURLWithPath: file.path)),
              !data.prefix(400).contains(0) else { return "" }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }

    /// Apple's on-device model on macOS 26 or later, otherwise Ollama if it is running.
    static func reply(_ prompt: String) async -> String? {
        // A model the person picked comes first.
        if LocalAI.llm != nil, let answer = await LocalAI.complete(prompt) { return answer }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability,
           let answer = try? await LanguageModelSession().respond(to: prompt) { return answer.content }
        #endif
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": "qwen2.5:3b", "prompt": prompt, "stream": false])
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["response"] as? String
    }
}
