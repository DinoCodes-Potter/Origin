import CryptoKit
import Foundation

/// The downloadable search models, listed fastest and least accurate first.
enum EmbeddingModel: String, CaseIterable, Identifiable {
    case minilm, bge, gemma, qwen
    var id: String { rawValue }

    var title: String {
        switch self {
        case .minilm: return "MiniLM L6"
        case .bge: return "BGE Small"
        case .gemma: return "EmbeddingGemma 2"
        case .qwen: return "Qwen3 0.6B"
        }
    }
    var note: String {
        switch self {
        case .minilm: return "Fastest, least accurate · English"
        case .bge: return "Fast, good · English"
        case .gemma: return "Slower, better · many languages"
        case .qwen: return "Slowest, most accurate · many languages"
        }
    }
    var size: String {
        switch self {
        case .minilm: return "25 MB"
        case .bge: return "37 MB"
        case .gemma: return "310 MB"
        case .qwen: return "639 MB"
        }
    }
    /// The `lang` of its vectors. Not a language code, so it never matches one by prefix.
    var code: String { "x-" + rawValue }
    var multilingual: Bool { self == .gemma || self == .qwen }

    var file: String {
        switch self {
        case .minilm: return "all-MiniLM-L6-v2-Q8_0.gguf"
        case .bge: return "bge-small-en-v1.5-q8_0.gguf"
        case .gemma: return "embeddinggemma-2-Q8_0.gguf"
        case .qwen: return "Qwen3-Embedding-0.6B-Q8_0.gguf"
        }
    }
    var url: URL {
        let path: String
        switch self {
        case .minilm: path = "second-state/All-MiniLM-L6-v2-Embedding-GGUF/resolve/main/"
        case .bge: path = "CompendiumLabs/bge-small-en-v1.5-gguf/resolve/main/"
        case .gemma: path = "ggml-org/embeddinggemma-2-GGUF/resolve/6ea3e3a309d12a4779cfda98b8c19800d2d5da71/"
        case .qwen: path = "Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/main/"
        }
        return URL(string: "https://huggingface.co/" + path + file)!
    }
    var sha256: String {
        switch self {
        case .minilm: return "263215c3cadd6e16740741a7624ab4cbb6c8e777688bd5331ecfbf5681c2f8ed"
        case .bge: return "ec38e8da142596baa913124ae50550de284b6916bf59577ef2f0cb9660c2f514"
        case .gemma: return "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135"
        case .qwen: return "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439"
        }
    }
    /// How the model turns its tokens into one vector.
    var pooling: String { self == .bge ? "cls" : self == .qwen ? "last" : "mean" }
    var context: Int { multilingual ? 2048 : 512 }
    /// What each model was trained to see in front of a search, and in front of a document.
    var queryPrefix: String {
        switch self {
        case .minilm: return ""
        case .bge: return "Represent this sentence for searching relevant passages: "
        case .gemma: return "task: search result | query: "
        case .qwen: return "Instruct: Given a web search query, retrieve relevant passages that answer the query\nQuery:"
        }
    }
    var documentPrefix: String { self == .gemma ? "title: none | text: " : "" }
    /// The weakest likeness worth showing. Starting points, not tuned on real libraries.
    var floor: Double { self == .minilm ? 0.25 : self == .bge ? 0.55 : self == .gemma ? 0.3 : 0.35 }
}

/// Optional models that search by meaning.
///
/// The one in use runs in the same llama.cpp program as the answer model, in its own process,
/// which is ended after a few quiet minutes. Without one, search uses Apple's built-in models.
final class Embedder: ObservableObject {
    static let shared = Embedder()

    private static var folder: URL { Library.folder.appendingPathComponent("Embedder") }
    private static func path(_ m: EmbeddingModel) -> URL { folder.appendingPathComponent(m.file) }
    private static func has(_ m: EmbeddingModel) -> Bool { FileManager.default.fileExists(atPath: path(m).path) }
    static var anyInstalled: Bool { EmbeddingModel.allCases.contains(where: has) }

    /// The model search uses. Safe to read from any thread.
    static var active: EmbeddingModel {
        EmbeddingModel(rawValue: UserDefaults.standard.string(forKey: "embedderModel") ?? "") ?? .bge
    }
    static var ready: Bool { Assistant.supported && has(active) && Assistant.server() != nil }

    /// The one highlighted in the list. It becomes the active one once it is downloaded.
    @Published var choice = Embedder.active {
        didSet { if installed.contains(choice) { use(choice) } }
    }
    @Published private(set) var installed = Set(EmbeddingModel.allCases.filter(Embedder.has))
    @Published private(set) var downloading: EmbeddingModel?
    /// Nil unless a download is under way.
    @Published private(set) var progress: Double?
    @Published private(set) var problem: String?

    /// Says what a model change is doing. Nil when there is nothing to do.
    @Published private(set) var updating: String?

    func report(_ text: String?) {
        DispatchQueue.main.async { self.updating = text }
    }

    private func use(_ m: EmbeddingModel) {
        UserDefaults.standard.set(m.rawValue, forKey: "embedderModel")
        stop()
        // Redoes the stored vectors with this model, from the stored text.
        DispatchQueue.global(qos: .utility).async { Library.shared.upgradeVectors() }
    }

    // MARK: Download

    private var task: URLSessionDownloadTask?
    private var watching: NSKeyValueObservation?

    func install() {
        guard Assistant.supported, progress == nil, Assistant.shared.downloading == nil else { return }
        problem = nil
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        downloading = choice
        progress = 0
        next()
    }

    private func next() {
        guard let wanted = downloading else { return }
        let runtime = Assistant.server() == nil
        if !runtime, Self.has(wanted) {
            progress = nil
            downloading = nil
            installed.insert(wanted)
            choice = wanted
            return
        }
        let hash = runtime ? Assistant.runtimeHash : wanted.sha256
        let staged = Self.folder.appendingPathComponent("download.part")
        var made: URLSessionDownloadTask?
        made = URLSession.shared.downloadTask(with: runtime ? Assistant.runtimeURL : wanted.url) { location, response, error in
            // The system deletes `location` when this returns.
            var moved = false
            if let location, (response as? HTTPURLResponse)?.statusCode == 200 {
                try? FileManager.default.removeItem(at: staged)
                moved = (try? FileManager.default.moveItem(at: location, to: staged)) != nil
            }
            let good = moved && Assistant.checksum(staged) == hash
            var placed = false
            if good, runtime {
                placed = Assistant.unpack(staged)
            } else if good {
                try? FileManager.default.removeItem(at: Self.path(wanted))
                placed = (try? FileManager.default.moveItem(at: staged, to: Self.path(wanted))) != nil
            }
            try? FileManager.default.removeItem(at: staged)
            DispatchQueue.main.async {
                guard self.task === made else { return }  // Cancelled meanwhile.
                if placed { self.next() }
                else {
                    self.progress = nil
                    self.downloading = nil
                    self.problem = error?.localizedDescription ?? "The download failed its check. Try again."
                }
            }
        }
        task = made
        watching = made?.progress.observe(\.fractionCompleted) { [weak self] value, _ in
            let done = value.fractionCompleted
            DispatchQueue.main.async {
                guard let self, self.task === made, let shown = self.progress, abs(done - shown) >= 0.01 else { return }
                self.progress = done
            }
        }
        made?.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
        downloading = nil
    }

    /// Deletes the highlighted model.
    func remove() {
        let gone = choice
        let wasActive = gone == Self.active
        if wasActive { stop() }
        try? FileManager.default.removeItem(at: Self.path(gone))
        installed.remove(gone)
        guard wasActive else { return }
        if let other = EmbeddingModel.allCases.first(where: { installed.contains($0) }) {
            choice = other
        } else {
            // No model left: Apple's takes over, working from the stored text.
            DispatchQueue.global(qos: .utility).async { Library.shared.upgradeVectors() }
        }
    }

    // MARK: Running

    /// Serialises starting and asking.
    private let work = NSLock()
    /// Guards the process, so `stop` never waits for a request.
    private let state = NSLock()
    private var process: Process?
    private var port = 0
    private var key = ""
    private var idle: DispatchWorkItem?
    private var failed = Date.distantPast
    private var lastQuery: (model: EmbeddingModel, text: String, vector: [Int8])?
    private var running: EmbeddingModel?

    func stop() {
        state.lock(); defer { state.unlock() }
        idle?.cancel()
        process?.terminate()
        process = nil
    }

    /// Loads the model ahead of the first search.
    func prewarm() {
        guard Self.ready else { return }
        DispatchQueue.global(qos: .userInitiated).async { _ = self.vectors(["warm up"], model: Self.active) }
    }

    func query(_ text: String, model: EmbeddingModel) -> [Int8]? {
        work.lock(); let known = lastQuery; work.unlock()
        if let known, known.model == model, known.text == text { return known.vector }
        guard let made = vectors([text], model: model, asQuery: true)?.first else { return nil }
        work.lock(); lastQuery = (model, text, made); work.unlock()
        return made
    }

    /// One unit-length vector per text, or nil if the model isn't available. Never call on the main thread.
    func vectors(_ texts: [String], model: EmbeddingModel, asQuery: Bool = false) -> [[Int8]]? {
        guard !Thread.isMainThread, !texts.isEmpty, model == Self.active, Self.ready else { return nil }
        work.lock(); defer { work.unlock() }
        guard start(model) else { return nil }
        let prefix = asQuery ? model.queryPrefix : model.documentPrefix
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/embeddings")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        // Kept short enough for the smallest model.
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["input": texts.map { prefix + String($0.prefix(600)) }])
        guard let data = Self.fetch(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]], rows.count == texts.count else { return nil }
        let out: [[Int8]] = rows.compactMap { row in
            guard let numbers = row["embedding"] as? [NSNumber] else { return nil }
            let raw = numbers.map(\.doubleValue)
            let length = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard length > 0 else { return nil }
            return raw.map { Int8(max(-127, min(127, ($0 / length * 127).rounded()))) }
        }
        return out.count == texts.count ? out : nil
    }

    private static func fetch(_ request: URLRequest) -> Data? {
        let done = DispatchSemaphore(value: 0)
        var out: Data?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { out = data }
            done.signal()
        }.resume()
        done.wait()
        return out
    }

    /// Only while `work` is held.
    private func start(_ model: EmbeddingModel) -> Bool {
        state.lock()
        idle?.cancel()
        let later = DispatchWorkItem { [weak self] in self?.stop() }
        idle = later
        DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: later)
        let alive = process?.isRunning == true
        if alive, running != model { process?.terminate(); process = nil }
        let usable = alive && running == model
        state.unlock()
        if usable { return true }
        // A model that just failed to start must not stall every search.
        guard Date().timeIntervalSince(failed) > 60, let server = Assistant.server(), let free = Assistant.freePort() else { return false }
        port = free
        key = UUID().uuidString
        let made = Process()
        made.executableURL = URL(fileURLWithPath: "/bin/sh")
        made.arguments = ["-c", Assistant.guardScript, server.path, "-m", Self.path(model).path,
                          "--host", "127.0.0.1", "--port", "\(port)", "--api-key", key,
                          "--embedding", "--pooling", model.pooling,
                          "-c", "\(model.context)", "-b", "\(model.context)", "-ub", "\(model.context)",
                          "-np", "1", "--cache-ram", "0"]
        made.standardInput = FileHandle.nullDevice
        made.standardOutput = FileHandle.nullDevice
        made.standardError = FileHandle.nullDevice
        guard (try? made.run()) != nil else { failed = Date(); return false }
        state.lock(); process = made; running = model; state.unlock()
        let health = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        for _ in 0..<1200 {
            if !made.isRunning { break }
            if Self.fetch(health) != nil { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        made.terminate()
        failed = Date()
        return false
    }
}
