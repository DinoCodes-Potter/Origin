import Foundation

struct FileRecord: Identifiable, Hashable {
    var id: String { path }

    let path: String
    let name: String
    let size: Int64
    let added: Date
    let source: Source
    /// Folded once at scan time so typing doesn't re-allocate strings.
    let nameKey: [UInt8]
    let siteKey: [UInt8]
    let ext: String

    init(path: String, name: String, size: Int64, added: Date, source: Source) {
        self.path = path; self.name = name; self.size = size; self.added = added; self.source = source
        nameKey = Fuzzy.key(name)
        siteKey = Fuzzy.key(source.site)
        ext = (name as NSString).pathExtension.lowercased()
    }

    var url: URL { URL(fileURLWithPath: path) }
}

enum Category: String, CaseIterable, Identifiable {
    case all = "All"
    case documents = "Documents"
    case images = "Images"
    case media = "Audio & Video"
    case archives = "Archives & Apps"

    var id: String { rawValue }

    private static let documentExts: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf",
        "csv", "epub", "md", "odt", "ods", "odp", "mobi",
    ]
    private static let imageExts: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "bmp", "svg", "psd", "ai", "raw", "dng",
    ]
    private static let mediaExts: Set<String> = [
        "mp3", "m4a", "wav", "aac", "flac", "aif", "aiff", "caf", "ogg", "opus", "m4b", "mp4", "mov", "m4v", "mkv", "avi", "webm",
    ]
    private static let archiveExts: Set<String> = [
        "zip", "dmg", "pkg", "gz", "tgz", "rar", "7z", "tar", "iso", "xz", "bz2", "app",
    ]

    func matches(_ ext: String) -> Bool {
        switch self {
        case .all: return true
        case .documents: return Self.documentExts.contains(ext)
        case .images: return Self.imageExts.contains(ext)
        case .media: return Self.mediaExts.contains(ext)
        case .archives: return Self.archiveExts.contains(ext)
        }
    }
}

enum TimeRange: String, CaseIterable, Identifiable {
    case any = "Any time"
    case day = "Past day"
    case week = "Past week"
    case month = "Past month"
    case year = "Past year"

    var id: String { rawValue }

    func cutoff(now: Date = Date()) -> Date? {
        let day: TimeInterval = 86_400
        switch self {
        case .any: return nil
        case .day: return now.addingTimeInterval(-day)
        case .week: return now.addingTimeInterval(-7 * day)
        case .month: return now.addingTimeInterval(-30 * day)
        case .year: return now.addingTimeInterval(-365 * day)
        }
    }
}

enum Finder {
    /// Words people type naturally ("invoice from amazon") that carry no meaning for matching.
    private static let fillerWords: Set<String> = ["from", "the", "a", "an", "of", "on", "via", "at", "in", "my", "that", "i", "downloaded"]

    static func tokens(_ query: String) -> [String] {
        query.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !fillerWords.contains($0) }
    }

    /// Every token must appear somewhere in the name or origin. Name hits rank above origin hits.
    static func filter(
        _ records: [FileRecord],
        query: String,
        site: String?,
        category: Category,
        range: TimeRange,
        now: Date = Date(),
        texts: [String: String] = [:]
    ) -> [FileRecord] {
        let words = tokens(query).map(Fuzzy.key)
        let wordStrings = words.map { String(decoding: $0, as: UTF8.self) }
        let cutoff = range.cutoff(now: now)
        let hasTexts = !texts.isEmpty

        var scored: [(record: FileRecord, score: Int)] = []
        scored.reserveCapacity(records.count)

        for record in records {
            if let site, record.source.site != site { continue }
            if let cutoff, record.added < cutoff { continue }
            if !category.matches(record.ext) { continue }

            var score = 0
            var ok = true
            for (index, word) in words.enumerated() {
                // Name beats site; the full address only matches literally, or long URLs match everything.
                let name = Fuzzy.score(word, in: record.nameKey).map { $0 * 2 }
                let site = Fuzzy.score(word, in: record.siteKey)
                if let best = [name, site].compactMap({ $0 }).max() {
                    score += best
                } else if record.source.searchText.utf8.count >= word.count,
                          record.source.searchText.contains(wordStrings[index]) {
                    score += 20
                } else if hasTexts,
                          texts[record.id]?.range(of: wordStrings[index],
                                                  options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    score += 15
                } else {
                    ok = false
                    break
                }
            }
            if ok { scored.append((record, score)) }
        }

        // Records arrive newest first, so with no words there is nothing to rank.
        if !words.isEmpty {
            scored.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.record.added > $1.record.added
            }
        }
        return scored.map(\.record)
    }

    struct SiteCount: Identifiable, Hashable {
        var id: String { site }
        let site: String
        let count: Int
    }

    static func sites(_ records: [FileRecord]) -> [SiteCount] {
        var counts: [String: Int] = [:]
        for record in records { counts[record.source.site, default: 0] += 1 }
        return counts
            .map { SiteCount(site: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.site < $1.site }
    }
}

enum Fuzzy {
    /// Lower-cased, accent-free bytes. ASCII (nearly every name) takes a fast path with no Foundation call.
    static func key(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            if byte >= 128 {
                return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
            }
            out.append(byte >= 65 && byte <= 90 ? byte + 32 : byte)
        }
        return out
    }

    static func score(_ word: [UInt8], in text: [UInt8]) -> Int? {
        text.withUnsafeBufferPointer { score(word, in: $0) }
    }

    /// Exact run first, then letters in order ("invce"), then one swapped pair ("amazno"). nil = no match.
    /// Works on raw memory so the name index can score millions of entries without allocating.
    static func score(_ word: [UInt8], in text: UnsafeBufferPointer<UInt8>) -> Int? {
        if let at = find(word, in: text) { return 100 + (boundary(text, at) ? 30 : 0) - min(at, 20) }
        guard word.count >= 3, text.count >= word.count else { return nil }
        var best: Int?
        for start in text.indices where text[start] == word[0] {
            var i = start, w = 0, bonus = 0, last = start - 1
            while i < text.count, w < word.count {
                if text[i] == word[w] {
                    if i == last + 1 { bonus += 6 }
                    if boundary(text, i) { bonus += 8 }
                    last = i
                    w += 1
                }
                i += 1
            }
            // Reject letters scattered too widely to be meant.
            if w == word.count, last - start < word.count * 3 {
                best = max(best ?? 0, 30 + bonus - (last - start - word.count))
            }
        }
        if best == nil, word.count >= 4 {
            for i in 0..<(word.count - 1) {
                var swapped = word
                swapped.swapAt(i, i + 1)
                if find(swapped, in: text) != nil { return 25 }
            }
        }
        // One letter too many ("origion") or one wrong ("origen").
        if best == nil, word.count >= 5, !word.contains(where: { $0 >= 48 && $0 <= 57 }) {  // not versions or years
            for i in 1..<word.count {
                var shorter = word
                shorter.remove(at: i)
                if find(shorter, in: text) != nil { return 22 }
            }
            if word.count >= 6 {
                for start in 0...(text.count - word.count) where text[start] == word[0] {
                    var wrong = 0, j = 1
                    while j < word.count, wrong < 2 {
                        if text[start + j] != word[j] { wrong += 1 }
                        j += 1
                    }
                    if wrong < 2 { return 20 }
                }
            }
        }
        return best
    }

    private static func find(_ word: [UInt8], in text: UnsafeBufferPointer<UInt8>) -> Int? {
        guard !word.isEmpty, text.count >= word.count else { return nil }
        let first = word[0]
        for i in 0...(text.count - word.count) where text[i] == first {
            var j = 1
            while j < word.count, text[i + j] == word[j] { j += 1 }
            if j == word.count { return i }
        }
        return nil
    }

    private static func boundary(_ text: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        i == 0 || " ._-/@()".utf8.contains(text[i - 1])
    }
}
