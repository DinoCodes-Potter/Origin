import Foundation
import NaturalLanguage
import SQLite3

/// What a piece of indexed text is, and so what its `locator` means.
enum ChunkKind: Int32 {
    case text = 0   // locator: first line number, or 0
    case page = 1   // locator: page index, from 0
    case frame = 2  // locator: seconds into a video
    case speech = 3 // locator: seconds into a recording
    case label = 4  // what a picture shows; no locator
    case heard = 5  // locator: seconds into a recording's sound
}

struct Chunk {
    let kind: ChunkKind
    let locator: Double
    let text: String
    /// What the picture model saw, for photos and video frames.
    var sight: [Int8]? = nil
}

/// One match inside one file.
struct LibraryHit: Equatable {
    let path: String
    let kind: ChunkKind
    let locator: Double
    let text: String
    let score: Double
    /// Found by meaning, not by the words themselves.
    let semantic: Bool
    /// Found by the picture model: the picture itself fits the query.
    var looks = false
    /// How well the file's contents fit the search, on the same scale as name matches (0...700).
    var rank = 0.0

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    var place: String {
        switch kind {
        case .page: return "Page \(Int(locator) + 1)"
        case .frame: return "Seen at \(Self.clock(locator))"
        case .speech: return "Said at \(Self.clock(locator))"
        case .heard: return "Heard at \(Self.clock(locator))"
        case .text: return locator > 0 ? "Line \(Int(locator))" : "Inside"
        case .label: return Extractor.sounds.contains((path as NSString).pathExtension.lowercased()) ? "Audio" : "Shows"
        }
    }

    /// The line shown under a result.
    var summary: String {
        if looks { return kind == .frame ? "≈ Looks like a match at \(Self.clock(locator))" : "≈ The picture looks like a match" }
        let body = text.replacingOccurrences(of: "\n", with: " ")
        return (semantic ? "≈ " : "") + place + " · " + String(body.prefix(120))
    }
}

/// A piece of a file handed to the model as evidence.
struct Passage {
    let path: String
    let place: String
    let text: String
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A thin, safe wrapper: every statement is prepared, bound and finalised in one call.
private final class Database {
    private var handle: OpaquePointer?

    init?(path: String, readOnly: Bool) {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    @discardableResult
    func exec(_ sql: String) -> Bool { sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK }

    var lastInsert: Int64 { sqlite3_last_insert_rowid(handle) }

    /// Values may be String, Int64, Double or Data. `row` returns false to stop early.
    @discardableResult
    func run(_ sql: String, _ values: [Any] = [], row: ((OpaquePointer) -> Bool)? = nil) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            switch value {
            case let v as String: sqlite3_bind_text(statement, i, v, -1, SQLITE_TRANSIENT)
            case let v as Int64: sqlite3_bind_int64(statement, i, v)
            case let v as Double: sqlite3_bind_double(statement, i, v)
            case let v as Data:
                _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT) }
            default: sqlite3_bind_null(statement, i)
            }
        }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                if let row, !row(statement) { return true }
            } else {
                return code == SQLITE_DONE
            }
        }
    }

    static func string(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }
}

/// Turns text into a vector with Apple's built-in sentence models, so search can match meaning.
/// Nothing is downloaded and nothing leaves the Mac. Each language has its own vector space.
final class Semantic {
    static let shared = Semantic()
    private let lock = NSLock()
    /// Most recently used last. Each sentence model is large, so only two are kept.
    private var sentence: [(language: String, model: NLEmbedding)] = []
    private var unavailable: Set<String> = []
    private var words: NLEmbedding?

    private func model(_ language: String) -> NLEmbedding? {
        if let i = sentence.firstIndex(where: { $0.language == language }) {
            let found = sentence.remove(at: i)
            sentence.append(found)
            return found.model
        }
        if unavailable.contains(language) { return nil }
        guard let made = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: language)) else {
            unavailable.insert(language)
            return nil
        }
        if sentence.count >= 2 { sentence.removeFirst() }
        sentence.append((language, made))
        return made
    }

    /// Gives the models' memory back. They load again when next needed.
    func release() {
        lock.lock(); defer { lock.unlock() }
        sentence = []
        words = nil
    }

    static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(400)))
        return recognizer.dominantLanguage?.rawValue ?? "en"
    }

    /// Unit-length, one signed byte per number, so a large library stays small in memory.
    func vector(_ text: String, language: String) -> [Int8]? {
        lock.lock(); defer { lock.unlock() }
        guard let model = model(language), let raw = model.vector(for: String(text.prefix(600))) else { return nil }
        let length = raw.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return nil }
        return raw.map { Int8(max(-127, min(127, ($0 / length * 127).rounded()))) }
    }

    /// Near-synonyms, used to match what a picture shows ("sea" finds "ocean").
    func neighbours(_ word: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if words == nil { words = NLEmbedding.wordEmbedding(for: .english) }
        guard let words, words.contains(word) else { return [] }
        return words.neighbors(for: word, maximumCount: 8).filter { $0.1 < 0.9 }.map { $0.0 }
    }
}

/// The content index: text, page numbers, video moments and vectors in one SQLite file.
final class Library {
    static let shared = Library()

    static var indexPath: String { folder.appendingPathComponent("library.sqlite").path }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Origin")
    }
    private static var file: URL { folder.appendingPathComponent("library.sqlite") }

    private let writeQueue = DispatchQueue(label: "origin.library.write", qos: .utility)
    private var writer: Database?
    private var reader: Database?
    private let readLock = NSLock()

    private struct Vectors {
        var ids: [Int64] = []
        /// Index into `names`, one byte per piece instead of one string each.
        var languages: [UInt8] = []
        var names: [String] = []
        var data: [Int8] = []
        var width: [Int] = []
        var start: [Int] = []
    }
    private var vectors: Vectors?
    private var vectorsStale = true
    private var vectorsLoaded = Date.distantPast

    private struct Sights {
        var ids: [Int64] = []
        var data: [Int8] = []
    }
    private static let sightWidth = 512
    private var sights: Sights?
    private var sightsStale = true
    private var sightsDeep = false
    private var sightsLoaded = Date.distantPast

    private init() {
        writeQueue.sync { open() }
    }

    private func open() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        guard let db = Database(path: Self.file.path, readOnly: false) else { return }
        db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;")
        db.exec("""
        CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, stamp TEXT);
        CREATE TABLE IF NOT EXISTS chunks(id INTEGER PRIMARY KEY AUTOINCREMENT, file INTEGER, kind INTEGER, loc REAL, body TEXT);
        CREATE INDEX IF NOT EXISTS chunks_file ON chunks(file);
        CREATE TABLE IF NOT EXISTS vectors(chunk INTEGER PRIMARY KEY, lang TEXT, vec BLOB);
        CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(body, content='chunks', content_rowid='id',
            tokenize="unicode61 remove_diacritics 2", prefix='2 3');
        CREATE VIRTUAL TABLE IF NOT EXISTS vocab USING fts5vocab(fts, 'row');
        CREATE TRIGGER IF NOT EXISTS chunks_in AFTER INSERT ON chunks BEGIN
            INSERT INTO fts(rowid, body) VALUES (new.id, new.body); END;
        CREATE TRIGGER IF NOT EXISTS chunks_out AFTER DELETE ON chunks BEGIN
            INSERT INTO fts(fts, rowid, body) VALUES ('delete', old.id, old.body);
            DELETE FROM vectors WHERE chunk = old.id; END;
        CREATE TABLE IF NOT EXISTS sights(chunk INTEGER PRIMARY KEY, vec BLOB);
        CREATE TRIGGER IF NOT EXISTS chunks_unseen AFTER DELETE ON chunks BEGIN
            DELETE FROM sights WHERE chunk = old.id; END;
        CREATE TABLE IF NOT EXISTS deep(chunk INTEGER PRIMARY KEY, vec BLOB);
        CREATE TABLE IF NOT EXISTS deep_done(file INTEGER PRIMARY KEY);
        CREATE TRIGGER IF NOT EXISTS chunks_shallow AFTER DELETE ON chunks BEGIN
            DELETE FROM deep WHERE chunk = old.id; END;
        CREATE TRIGGER IF NOT EXISTS files_shallow AFTER DELETE ON files BEGIN
            DELETE FROM deep_done WHERE file = old.id; END;
        """)
        writer = db
        readLock.lock()
        reader = Database(path: Self.file.path, readOnly: true)
        readLock.unlock()
    }

    private func read<T>(_ body: (Database) -> T, _ fallback: T) -> T {
        readLock.lock(); defer { readLock.unlock() }
        guard let reader else { return fallback }
        return body(reader)
    }

    // MARK: Writing

    func stamps() -> [String: String] {
        read({ db in
            var out: [String: String] = [:]
            db.run("SELECT path, stamp FROM files") { s in
                out[Database.string(s, 0)] = Database.string(s, 1)
                return true
            }
            return out
        }, [:])
    }

    func stamp(of path: String) -> String? {
        read({ db in
            var out: String?
            db.run("SELECT stamp FROM files WHERE path = ?", [path]) { s in
                out = Database.string(s, 0)
                return false
            }
            return out
        }, nil as String?)
    }

    /// Every indexed file inside a folder. "0" is the character after "/", so this uses the path index.
    func paths(under folder: String) -> [String] {
        read({ db in
            var out: [String] = []
            db.run("SELECT path FROM files WHERE path >= ? AND path < ?", [folder + "/", folder + "0"]) { s in
                out.append(Database.string(s, 0))
                return true
            }
            return out
        }, [])
    }

    /// False means it was stopped part way and nothing was written.
    @discardableResult
    func replace(path: String, stamp: String, chunks: [Chunk], keepGoing: () -> Bool = { true }) -> Bool {
        // Vectors are made before the transaction, which keeps the write lock short.
        // A large code or data file has hundreds of pieces; meaning is only worked out for its opening ones.
        // Every piece is still searchable by its words.
        let documents: Set<String> = ["pdf", "txt", "md", "rtf", "doc", "docx", "odt", "pages", "pptx"]
        let limit = documents.contains((path as NSString).pathExtension.lowercased()) ? Int.max : 40
        var made: [(Chunk, String, [Int8]?, Bool)] = chunks.enumerated().map { index, chunk in
            let language = chunk.kind == .label || chunk.kind == .frame ? "en" : Semantic.language(of: chunk.text)
            let wanted = (!Indexer.wholeMac || Indexer.inHome(path)) && chunk.text.count >= 12 && (chunk.kind != .text || index < limit)
            return (chunk, language, wanted && keepGoing() ? Semantic.shared.vector(chunk.text, language: language) : nil, wanted)
        }
        // The downloaded model takes over: every language if it knows many, otherwise English.
        let model = Embedder.active
        let code = model.code
        let takes = Embedder.ready ? made.indices.filter { made[$0].3 && (model.multilingual || made[$0].1 == "en") } : []
        for start in stride(from: 0, to: takes.count, by: 16) {
            guard keepGoing() else { return false }
            let batch = Array(takes[start..<min(start + 16, takes.count)])
            guard let better = Embedder.shared.vectors(batch.map { made[$0].0.text }, model: model) else { break }
            for (i, vector) in zip(batch, better) { made[i].1 = code; made[i].2 = vector }
        }
        guard keepGoing() else { return false }
        writeQueue.sync {
            guard let db = writer else { return }
            db.exec("BEGIN")
            delete(path, in: db)
            db.run("INSERT INTO files(path, stamp) VALUES (?, ?)", [path, stamp])
            let file = db.lastInsert
            for (chunk, language, vector, _) in made {
                db.run("INSERT INTO chunks(file, kind, loc, body) VALUES (?, ?, ?, ?)",
                       [file, Int64(chunk.kind.rawValue), chunk.locator, chunk.text])
                let id = db.lastInsert
                if let vector {
                    let blob = vector.withUnsafeBufferPointer { Data(buffer: $0) }
                    db.run("INSERT OR REPLACE INTO vectors(chunk, lang, vec) VALUES (?, ?, ?)", [id, language, blob])
                }
                if let sight = chunk.sight, sight.count == Self.sightWidth {
                    let blob = sight.withUnsafeBufferPointer { Data(buffer: $0) }
                    db.run("INSERT OR REPLACE INTO sights(chunk, vec) VALUES (?, ?)", [id, blob])
                }
            }
            db.exec("COMMIT")
        }
        markStale()
        return true
    }

    private let upgrading = NSLock()

    private func forgetVectors() {
        readLock.lock(); vectors = nil; readLock.unlock()
    }

    /// Redoes stored vectors with the model in use, from the stored text. No file is read again,
    /// Brings stored meaning data in line with the model in use (Apple's, if none is downloaded).
    /// It works from the stored text, so no file is read again.
    func upgradeVectors() {
        guard upgrading.try() else { return }
        defer {
            upgrading.unlock()
            Embedder.shared.report(nil)
            // Searches see the new vectors at once, not after the usual half minute.
            forgetVectors()
        }
        forgetVectors()
        var last: Int64 = 0
        var done = 0
        var total = 0
        var current = ""
        while true {
            Indexer.holdWhilePaused()
            let apple = Embedder.usesApple
            if !apple, !Embedder.ready { return }
            let model = Embedder.active
            let others = apple ? "v.lang LIKE ?"
                : model.multilingual ? "v.lang != ?" : "(v.lang = 'en' OR v.lang LIKE 'x-%') AND v.lang != ?"
            let wanted = apple ? "x-%" : model.code
            // Switched part way through: start again for the new one.
            if current != wanted {
                current = wanted
                last = 0
                done = 0
                total = read({ db in
                    var count = 0
                    db.run("SELECT count(*) FROM vectors v WHERE \(others)", [wanted]) { s in
                        count = Int(sqlite3_column_int64(s, 0))
                        return false
                    }
                    return count
                }, 0)
            }
            let batch: [(Int64, String)] = read({ db in
                var out: [(Int64, String)] = []
                db.run("SELECT v.chunk, c.body FROM vectors v JOIN chunks c ON c.id = v.chunk WHERE \(others) AND v.chunk > ? ORDER BY v.chunk LIMIT 16", [wanted, last]) { s in
                    out.append((sqlite3_column_int64(s, 0), Database.string(s, 1)))
                    return true
                }
                return out
            }, [])
            guard let end = batch.last?.0 else { return }
            Embedder.shared.report("Updating search data from stored text: \(done) of \(total). Your files are not being read again.")
            // An English-only model leaves other languages to Apple's.
            let languages = batch.map { !apple && model.multilingual ? "en" : Semantic.language(of: $0.1) }
            let mine = apple ? [] : batch.indices.filter { languages[$0] == "en" }
            var made: [(Int64, String, [Int8])] = []
            if !mine.isEmpty {
                guard let better = Embedder.shared.vectors(mine.map { batch[$0].1 }, model: model) else {
                    if model != Embedder.active || Embedder.usesApple { continue }
                    return
                }
                // The person may have changed their own model while this batch was away.
                if model.code != wanted { continue }
                made = zip(mine, better).map { (batch[$0].0, wanted, $1) }
            }
            for i in batch.indices where apple || languages[i] != "en" {
                if let vector = Semantic.shared.vector(batch[i].1, language: languages[i]) {
                    made.append((batch[i].0, languages[i], vector))
                }
            }
            writeQueue.sync {
                guard let db = writer else { return }
                db.exec("BEGIN")
                for (chunk, language, vector) in made {
                    let blob = vector.withUnsafeBufferPointer { Data(buffer: $0) }
                    db.run("UPDATE vectors SET lang = ?, vec = ? WHERE chunk = ?", [language, blob, chunk])
                }
                db.exec("COMMIT")
            }
            last = end
            done += batch.count
            markStale()
        }
    }

    // MARK: EmbeddingGemma's pictures and sound

    func deepPending(after id: Int64) -> [(id: Int64, path: String)] {
        read({ db in
            var out: [(id: Int64, path: String)] = []
            db.run("SELECT id, path FROM files WHERE id > ? AND id NOT IN (SELECT file FROM deep_done) ORDER BY id LIMIT 200", [id]) { s in
                out.append((sqlite3_column_int64(s, 0), Database.string(s, 1)))
                return true
            }
            return out
        }, [])
    }

    /// Forgets what was seen and heard, so it can be done again.
    func clearDeep() {
        writeQueue.sync {
            guard let db = writer else { return }
            db.exec("BEGIN; DELETE FROM chunks WHERE id IN (SELECT chunk FROM deep); DELETE FROM deep; DELETE FROM deep_done; COMMIT;")
        }
        markStale()
    }

    func addDeep(file: Int64, moments: [DeepMedia.Moment]) {
        writeQueue.sync {
            guard let db = writer else { return }
            var exists = false
            db.run("SELECT 1 FROM files WHERE id = ?", [file]) { _ in exists = true; return false }
            guard exists else { return }  // Changed or removed while it was being read.
            db.exec("BEGIN")
            for moment in moments {
                db.run("INSERT INTO chunks(file, kind, loc, body) VALUES (?, ?, ?, ?)",
                       [file, Int64(moment.kind.rawValue), moment.time, ""])
                let blob = moment.vector.withUnsafeBufferPointer { Data(buffer: $0) }
                db.run("INSERT OR REPLACE INTO deep(chunk, vec) VALUES (?, ?)", [db.lastInsert, blob])
            }
            db.run("INSERT OR REPLACE INTO deep_done(file) VALUES (?)", [file])
            db.exec("COMMIT")
        }
        if !moments.isEmpty { markStale() }
    }

    /// Pictures, frames and sounds that fit the phrase, as far as EmbeddingGemma can tell.
    private func sensed(_ phrase: String) -> [(chunk: Int64, score: Double)] {
        guard Embedder.deepReady, phrase.filter({ $0.isLetter }).count >= 3,
              let asked = DeepMedia.shared.query(phrase) else { return [] }
        func dot(_ a: [Int8], _ b: UnsafeRawBufferPointer) -> Double {
            var sum: Int32 = 0
            for k in 0..<a.count { sum &+= Int32(a[k]) &* Int32(Int8(bitPattern: b[k])) }
            return Double(sum) / (127.0 * 127.0)
        }
        // Read row by row from disk, so nothing more is held in memory.
        return read({ db in
            var scored: [(chunk: Int64, score: Double)] = []
            db.run("SELECT chunk, vec FROM deep") { row in
                let count = Int(sqlite3_column_bytes(row, 1))
                guard count == asked.query.count, let blob = sqlite3_column_blob(row, 1) else { return true }
                let item = UnsafeRawBufferPointer(start: blob, count: count)
                let usual = asked.baseline.reduce(0) { $0 + dot($1, item) } / Double(asked.baseline.count)
                // Set from a small test of photos, screenshots and speech, not from real libraries.
                let lead = dot(asked.query, item) - usual
                if lead >= 0.035 { scored.append((sqlite3_column_int64(row, 0), lead)) }
                return true
            }
            scored.sort { $0.score > $1.score }
            guard let best = scored.first?.score else { return [] }
            return Array(scored.prefix { $0.score >= best - 0.1 }.prefix(240))
        }, [])
    }

    private func delete(_ path: String, in db: Database) {
        db.run("DELETE FROM chunks WHERE file IN (SELECT id FROM files WHERE path = ?)", [path])
        db.run("DELETE FROM files WHERE path = ?", [path])
    }

    func remove(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        writeQueue.sync {
            guard let db = writer else { return }
            db.exec("BEGIN")
            for path in paths { delete(path, in: db) }
            db.exec("COMMIT")
        }
        markStale()
    }

    /// Removes every trace of these files, including from the write-ahead log.
    func purge(_ paths: [String]) {
        remove(paths)
        writeQueue.sync {
            writer?.exec("INSERT INTO fts(fts) VALUES ('optimize')")
            writer?.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    func erase() {
        writeQueue.sync {
            readLock.lock()
            reader = nil
            vectors = nil
            sights = nil
            readLock.unlock()
            writer = nil
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: Self.file.path + suffix)
            }
            open()
        }
        markStale()
    }

    private func markStale() {
        readLock.lock(); vectorsStale = true; sightsStale = true; readLock.unlock()
    }

    // MARK: Reading

    /// Frees the in-memory copy of the vectors. The index on disk is untouched.
    func relax() {
        readLock.lock(); vectors = nil; sights = nil; readLock.unlock()
    }

    func stats() -> (files: Int, chunks: Int, bytes: Int64) {
        var files = 0, chunks = 0
        _ = read({ db in
            db.run("SELECT (SELECT count(*) FROM files), (SELECT count(*) FROM chunks)") { s in
                files = Int(sqlite3_column_int64(s, 0))
                chunks = Int(sqlite3_column_int64(s, 1))
                return false
            }
        }, false)
        var bytes: Int64 = 0
        for suffix in ["", "-wal"] {
            let attributes = try? FileManager.default.attributesOfItem(atPath: Self.file.path + suffix)
            bytes += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return (files, chunks, bytes)
    }

    /// Every indexed piece of one file, in order.
    func chunks(of path: String) -> [Chunk] {
        read({ db in
            var out: [Chunk] = []
            db.run("SELECT kind, loc, body FROM chunks WHERE file = (SELECT id FROM files WHERE path = ?) ORDER BY loc, id", [path]) { s in
                if let kind = ChunkKind(rawValue: sqlite3_column_int(s, 0)) {
                    out.append(Chunk(kind: kind, locator: sqlite3_column_double(s, 1), text: Database.string(s, 2)))
                }
                return true
            }
            return out
        }, [])
    }

    private static func quoted(_ word: String) -> String {
        "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"*"
    }

    /// Words in the index spelt almost like this one.
    private func spellings(_ word: String) -> [String] {
        guard word.count >= 4, let first = word.first else { return [] }
        let allowed = word.count >= 8 ? 2 : 1
        return read({ db in
            var out: [String] = []
            let low = String(first)
            db.run("SELECT term FROM vocab WHERE term >= ? AND term < ? AND length(term) BETWEEN ? AND ?",
                   [low, low + "\u{10FFFF}", Int64(word.count - allowed), Int64(word.count + allowed)]) { s in
                let term = Database.string(s, 0)
                if Self.distance(Array(word), Array(term)) <= allowed { out.append(term) }
                return out.count < 6
            }
            return out
        }, [])
    }

    /// Edit distance where swapping two neighbouring letters counts once.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var rows = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { rows[i][0] = i }
        for j in 0...b.count { rows[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { best = min(best, rows[i - 2][j - 2] + 1) }
                rows[i][j] = best
            }
        }
        return rows[a.count][b.count]
    }

    private struct Row {
        let file: Int64
        let chunk: Int64
        let score: Double
    }

    private func matches(_ expression: String, labelsOnly: Bool = false) -> [Row] {
        let filter = labelsOnly ? " AND c.kind IN (2, 4)" : ""
        return read({ db in
            var out: [Row] = []
            db.run("""
                SELECT c.file, c.id, bm25(fts) FROM fts JOIN chunks c ON c.id = fts.rowid
                WHERE fts MATCH ?\(filter) ORDER BY bm25(fts) LIMIT 4000
                """, [expression]) { s in
                out.append(Row(file: sqlite3_column_int64(s, 0), chunk: sqlite3_column_int64(s, 1),
                               score: -sqlite3_column_double(s, 2)))
                return true
            }
            return out
        }, [])
    }

    private func hit(chunk: Int64, score: Double, semantic: Bool) -> LibraryHit? {
        read({ db in
            var found: LibraryHit?
            db.run("SELECT f.path, c.kind, c.loc, c.body FROM chunks c JOIN files f ON f.id = c.file WHERE c.id = ?", [chunk]) { s in
                if let kind = ChunkKind(rawValue: sqlite3_column_int(s, 1)) {
                    found = LibraryHit(path: Database.string(s, 0), kind: kind, locator: sqlite3_column_double(s, 2),
                                       text: Database.string(s, 3), score: score, semantic: semantic)
                }
                return false
            }
            return found
        }, nil)
    }

    /// "photo", "picture" and the like say what kind of file is wanted, not what is written in it.
    static let pictureWords: Set<String> = ["photo", "photos", "picture", "pictures", "image", "images", "pic", "pics"]

    /// The best match in each file, strongest first.
    func search(_ words: [String], phrase: String, limit: Int = 200, alive: () -> Bool) -> [LibraryHit] {
        var clean = words.map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
        guard clean.reduce(0, { $0 + $1.count }) >= 2 else { return [] }
        defer { Memory.used() }

        var wantsPicture = false
        for edge in [0, 1] where clean.count > 1 {
            let i = edge == 0 ? 0 : clean.count - 1
            if Self.pictureWords.contains(clean[i].lowercased()) { clean.remove(at: i); wantsPicture = true }
        }
        if clean.count > 1, clean[0].lowercased() == "of", wantsPicture { clean.removeFirst() }

        // A file must cover every word, though the words may sit on different pages.
        var covered: [Int64: Set<Int>] = [:]
        var perChunk: [Int64: (file: Int64, words: Int, score: Double, guessed: Bool)] = [:]
        for (index, word) in clean.enumerated() {
            if !alive() { return [] }
            var rows = matches(Self.quoted(word))
            var guessed = false
            if rows.isEmpty {
                let close = spellings(word)
                if !close.isEmpty { rows = matches(close.map(Self.quoted).joined(separator: " OR ")); guessed = true }
            }
            let near = Semantic.shared.neighbours(word)
            if !near.isEmpty {
                rows += matches(near.map(Self.quoted).joined(separator: " OR "), labelsOnly: true)
                    .map { Row(file: $0.file, chunk: $0.chunk, score: $0.score * 0.4) }
            }
            var counted = Set<Int64>()
            for row in rows {
                covered[row.file, default: []].insert(index)
                guard counted.insert(row.chunk).inserted else { continue }
                var entry = perChunk[row.chunk] ?? (row.file, 0, 0, false)
                entry.words += 1
                entry.score += row.score
                entry.guessed = entry.guessed || guessed
                perChunk[row.chunk] = entry
            }
        }
        var best: [Int64: (chunk: Int64, score: Double, together: Bool, guessed: Bool)] = [:]
        for (chunk, entry) in perChunk where covered[entry.file]?.count == clean.count {
            // Words together in one place beat words scattered through a file.
            let score = Double(entry.words) * 100 + entry.score
            if score > (best[entry.file]?.score ?? -Double.infinity) {
                best[entry.file] = (chunk, score, entry.words >= clean.count, entry.guessed)
            }
        }
        let wanted = clean.joined(separator: " ").lowercased()
        var found: [String: LibraryHit] = [:]
        for match in best.values.sorted(by: { $0.score > $1.score }).prefix(limit) {
            guard var made = hit(chunk: match.chunk, score: match.score, semantic: false) else { continue }
            // Words strewn across a big archive or document say little about it.
            made.rank = match.together ? 500 : 220
            if match.together, clean.count > 1, made.text.lowercased().contains(wanted) { made.rank += 60 }
            if match.guessed { made.rank -= 60 }
            if wantsPicture, Extractor.images.contains((made.path as NSString).pathExtension.lowercased()) { made.rank += 100 }
            found[made.path] = made
        }

        if alive() {
            // Pictures that fit the whole phrase, whatever their names or labels say.
            let seen = (viewed(phrase, alive: alive) + sensed(phrase)).sorted { $0.score > $1.score }
            let top = seen.first?.score ?? 0
            for match in seen {
                guard var made = hit(chunk: match.chunk, score: match.score, semantic: true) else { continue }
                made.looks = true
                // 1 for the best picture, falling to 0 at the cut-off.
                let closeness = max(0, 1 - (top - match.score) / 0.08)
                made.rank = wantsPicture ? 400 + 260 * closeness : 300 + 180 * closeness
                if made.rank > (found[made.path]?.rank ?? 0) { found[made.path] = made }
            }
            let meant = nearest(clean.joined(separator: " "), alive: alive)
            let closest = meant.first?.score ?? 0
            for match in meant {
                guard var made = hit(chunk: match.chunk, score: match.score, semantic: true) else { continue }
                // Three words or more reads as a description, so meaning counts for more.
                made.rank = clean.count >= 3 ? 260 + 220 * max(0, 1 - (closest - match.score) / 0.12) : 100 + 150 * match.score
                if found[made.path] == nil { found[made.path] = made }
            }
        }
        return found.values.sorted {
            $0.rank != $1.rank ? $0.rank > $1.rank : $0.score != $1.score ? $0.score > $1.score : $0.path < $1.path
        }
    }

    private static let smallTalk: Set<String> = Set(("a an the is are was were be been do does did of in on at to for from with about " +
        "and or not what which who whom when where why how my me i we our your you it its this that these those there " +
        "can could would should will have has had any some tell give show find list summarise summarize explain file files say says said")
        .split(separator: " ").map(String.init))

    /// The pieces of your files most likely to answer a question. Any word may match; rarer ones count for more.
    func passages(_ question: String, limit: Int) -> [Passage] {
        defer { Memory.used() }
        let all = question.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var words = all.filter { $0.count >= 2 && !Self.smallTalk.contains($0) }
        if words.isEmpty { words = all.filter { $0.count >= 2 } }
        words = Array(words.prefix(12))
        guard !words.isEmpty else { return [] }
        // Two rankings, merged by position, so their scores need not be comparable.
        var score: [Int64: Double] = [:]
        for (i, row) in matches(words.map(Self.quoted).joined(separator: " OR ")).prefix(60).enumerated() {
            score[row.chunk, default: 0] += 1 / Double(20 + i)
        }
        for (i, row) in nearest(question, alive: { true }).enumerated() {
            score[row.chunk, default: 0] += 1 / Double(20 + i)
        }
        // A file named after the subject counts, even if its text never repeats the word.
        let named = words.filter { $0.count >= 4 }
        if !named.isEmpty {
            var ids: [Int64] = []
            read({ db in
                db.run("SELECT id, path FROM files") { s in
                    let name = (Database.string(s, 1) as NSString).lastPathComponent.lowercased()
                    if named.contains(where: { name.contains($0) }) { ids.append(sqlite3_column_int64(s, 0)) }
                    return ids.count < 8
                }
                for id in ids {
                    db.run("SELECT id FROM chunks WHERE file = ? AND kind != 4 AND body != '' ORDER BY id LIMIT 2", [id]) { s in
                        score[sqlite3_column_int64(s, 0), default: 0] += 1 / 24.0
                        return true
                    }
                }
            }, ())
        }
        let hidden = SourceIndex.excluded
        var perFile: [String: Int] = [:]
        var out: [Passage] = []
        for (chunk, _) in score.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
            if out.count >= limit { break }
            guard let found = hit(chunk: chunk, score: 0, semantic: false), found.kind != .label,
                  perFile[found.path, default: 0] < 2, !SourceIndex.isExcluded(found.path, hidden),
                  FileManager.default.fileExists(atPath: found.path) else { continue }
            perFile[found.path, default: 0] += 1
            // A long piece is cut around the first word that matched, not at its start.
            var text = found.text
            if text.count > 700, let at = words.compactMap({ text.range(of: $0, options: .caseInsensitive)?.lowerBound }).min() {
                text = String(text[(text.index(at, offsetBy: -200, limitedBy: text.startIndex) ?? text.startIndex)...])
            }
            out.append(Passage(path: found.path, place: found.place, text: text))
        }
        return out
    }

    private func loadVectors() -> Vectors {
        readLock.lock()
        // While indexing, reload at most every 30 seconds.
        if let current = vectors, !vectorsStale || Date().timeIntervalSince(vectorsLoaded) < 30 {
            readLock.unlock()
            return current
        }
        readLock.unlock()
        // Drop the old copy first, so two are never held at once.
        readLock.lock(); vectors = nil; readLock.unlock()
        let fresh: Vectors = read({ db in
            var v = Vectors()
            var codes: [String: UInt8] = [:]
            db.run("SELECT count(*), sum(length(vec)) FROM vectors") { s in
                let count = min(Int(sqlite3_column_int64(s, 0)), 400_000)
                v.ids.reserveCapacity(count)
                v.languages.reserveCapacity(count)
                v.start.reserveCapacity(count)
                v.width.reserveCapacity(count)
                v.data.reserveCapacity(Int(sqlite3_column_int64(s, 1)))
                return false
            }
            db.run("SELECT chunk, lang, vec FROM vectors") { s in
                let count = Int(sqlite3_column_bytes(s, 2))
                guard count > 0, let blob = sqlite3_column_blob(s, 2) else { return true }
                v.ids.append(sqlite3_column_int64(s, 0))
                let language = Database.string(s, 1)
                if let code = codes[language] { v.languages.append(code) }
                else {
                    let code = UInt8(min(v.names.count, 255))
                    codes[language] = code
                    v.names.append(language)
                    v.languages.append(code)
                }
                v.start.append(v.data.count)
                v.width.append(count)
                v.data.append(contentsOf: UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Int8.self), count: count))
                return v.ids.count < 400_000
            }
            return v
        }, Vectors())
        readLock.lock()
        vectors = fresh
        vectorsStale = false
        vectorsLoaded = Date()
        readLock.unlock()
        return fresh
    }

    private func loadSights() -> Sights {
        let deep = Embedder.deepReady
        readLock.lock()
        if let current = sights, sightsDeep == deep, !sightsStale || Date().timeIntervalSince(sightsLoaded) < 30 {
            readLock.unlock()
            return current
        }
        readLock.unlock()
        readLock.lock(); sights = nil; readLock.unlock()
        let fresh: Sights = read({ db in
            var s = Sights()
            db.run("SELECT count(*) FROM sights") { row in
                let count = min(Int(sqlite3_column_int64(row, 0)), 400_000)
                s.ids.reserveCapacity(count)
                s.data.reserveCapacity(count * Self.sightWidth)
                return false
            }
            let rest = deep ? " WHERE chunk NOT IN (SELECT c.id FROM chunks c WHERE c.file IN (SELECT x.file FROM chunks x JOIN deep d ON d.chunk = x.id))" : ""
            db.run("SELECT chunk, vec FROM sights" + rest) { row in
                guard Int(sqlite3_column_bytes(row, 1)) == Self.sightWidth, let blob = sqlite3_column_blob(row, 1) else { return true }
                s.ids.append(sqlite3_column_int64(row, 0))
                s.data.append(contentsOf: UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Int8.self), count: Self.sightWidth))
                return s.ids.count < 400_000
            }
            return s
        }, Sights())
        readLock.lock()
        sights = fresh
        sightsStale = false
        sightsDeep = deep
        sightsLoaded = Date()
        readLock.unlock()
        return fresh
    }

    /// Photos and video frames that look like the phrase, best first.
    private func viewed(_ phrase: String, alive: () -> Bool) -> [(chunk: Int64, score: Double)] {
        guard Sight.enabled, phrase.filter({ $0.isLetter }).count >= 3 else { return [] }
        let all = loadSights()
        guard !all.ids.isEmpty, let asked = Sight.shared.query(phrase) else { return [] }
        var scored: [(chunk: Int64, score: Double)] = []
        all.data.withUnsafeBufferPointer { data in
            for i in all.ids.indices {
                if i % 4096 == 0, !alive() { return }
                let picture = UnsafeBufferPointer(rebasing: data[i * Self.sightWidth ..< (i + 1) * Self.sightWidth])
                if let score = SightMatch.score(picture: picture, query: asked.query, baseline: asked.baseline) {
                    scored.append((all.ids[i], Double(score)))
                }
            }
        }
        // Far weaker than the best one is noise. Several frames of one video may pass, so cut generously.
        scored.sort { $0.score > $1.score }
        guard let best = scored.first?.score else { return [] }
        return Array(scored.prefix { $0.score >= best - 0.08 }.prefix(240))
    }

    private func nearest(_ query: String, alive: () -> Bool) -> [(chunk: Int64, score: Double)] {
        guard query.count >= 4 else { return [] }
        let all = loadVectors()
        guard !all.ids.isEmpty else { return [] }
        // Loading a model for every language ever indexed took hundreds of megabytes.
        var likely = ["en"] + Locale.preferredLanguages.map { String($0.prefix(2)) }
        if query.count >= 12 { likely.insert(Semantic.language(of: query), at: 0) }
        var queries: [UInt8: [Int8]] = [:]
        for want in likely where queries.count < 2 {
            guard let i = all.names.firstIndex(where: { $0.hasPrefix(want) }), i < 255, queries[UInt8(i)] == nil,
                  let v = Semantic.shared.vector(query, language: all.names[i]) else { continue }
            queries[UInt8(i)] = v
        }
        var small: UInt8?
        let model = Embedder.active
        if let i = all.names.firstIndex(of: model.code), i < 255, let v = Embedder.shared.query(query, model: model) {
            small = UInt8(i)
            queries[UInt8(i)] = v
        }
        // EmbeddingGemma gives any two texts a high likeness, so a match has to beat sentences that say nothing.
        let usual = model.judgedByLead && small != nil ? DeepMedia.shared.query(query)?.baseline ?? [] : []
        var scored: [(chunk: Int64, score: Double, order: Double)] = []
        for i in all.ids.indices {
            if i % 4096 == 0, !alive() { return [] }
            guard let q = queries[all.languages[i]], q.count == all.width[i] else { continue }
            var dot: Int32 = 0
            let start = all.start[i]
            for k in 0..<q.count { dot &+= Int32(q[k]) &* Int32(all.data[start + k]) }
            let cosine = Double(dot) / (127.0 * 127.0)
            var order = cosine
            // Without its neutral sentences EmbeddingGemma's likeness can't be judged.
            if all.languages[i] == small, model.judgedByLead, usual.isEmpty { continue }
            if all.languages[i] == small, !usual.isEmpty {
                let neutral = usual.reduce(0.0) { sum, other in
                    var dot: Int32 = 0
                    for k in 0..<other.count { dot &+= Int32(other[k]) &* Int32(all.data[start + k]) }
                    return sum + Double(dot) / (127.0 * 127.0)
                }
                order = cosine - neutral / Double(usual.count)
                if order < model.floor { continue }
            } else if cosine < (all.languages[i] == small ? model.floor : 0.45) {
                continue
            }
            scored.append((all.ids[i], cosine, order))
        }
        scored.sort { $0.order > $1.order }
        // Far weaker than the best one is noise.
        if !usual.isEmpty, let best = scored.first?.order { scored.removeAll { $0.order < best - 0.1 } }
        return scored.prefix(40).map { ($0.chunk, $0.score) }
    }
}

/// Gives caches and models back once searching has stopped. Everything reloads on demand.
enum Memory {
    private static let queue = DispatchQueue(label: "origin.memory", qos: .utility)
    private static var pending: DispatchWorkItem?
    private static var pressure: DispatchSourceMemoryPressure?

    /// Call after using something large. It is freed after 90 quiet seconds.
    static func used() {
        queue.async {
            pending?.cancel()
            let job = DispatchWorkItem { release() }
            pending = job
            queue.asyncAfter(deadline: .now() + 90, execute: job)
        }
    }

    /// Frees at once when the Mac itself runs short.
    static func watch() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler {
            release()
            Embedder.shared.stop()
            DispatchQueue.main.async { Assistant.shared.relax() }
        }
        source.resume()
        pressure = source
    }

    private static func release() {
        Library.shared.relax()
        Semantic.shared.release()
        Sight.shared.relax()
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
