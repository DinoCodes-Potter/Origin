import AVFoundation
import CryptoKit
import ImageIO
import Foundation

/// The downloadable search models, listed fastest and least accurate first.
enum EmbeddingModel: String, CaseIterable, Identifiable {
    case minilm, bge, gemma, qwen
    /// A model the person runs themselves (see `LocalAI`). It is not in the download list.
    case custom
    static var allCases: [EmbeddingModel] { [.minilm, .bge, .gemma, .qwen] }
    var id: String { rawValue }
    /// These give any two texts a high likeness, or an unknown one, so a match must beat neutral sentences.
    var judgedByLead: Bool { self == .gemma || self == .custom }

    var title: String {
        switch self {
        case .minilm: return "MiniLM L6"
        case .bge: return "BGE Small"
        case .gemma: return "EmbeddingGemma 2"
        case .qwen: return "Qwen3 0.6B"
        case .custom: return LocalAI.embedder ?? "Your model"
        }
    }
    var note: String {
        switch self {
        case .minilm: return "Fastest, least accurate · English"
        case .bge: return "Fast, good · English"
        case .gemma: return "Pictures, sound and text · many languages"
        case .qwen: return "Slowest, most accurate · many languages"
        case .custom: return "Your own model"
        }
    }
    var size: String {
        switch self {
        case .minilm: return "25 MB"
        case .bge: return "37 MB"
        case .gemma: return "865 MB"
        case .qwen: return "639 MB"
        case .custom: return ""
        }
    }
    /// EmbeddingGemma's second part, which lets it take pictures and sound. 555 MB.
    static let mediaFile = "mmproj-embeddinggemma-2-Q8_0.gguf"
    static let mediaURL = URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/6ea3e3a309d12a4779cfda98b8c19800d2d5da71/" + mediaFile)!
    static let mediaHash = "0531309472a6bc6f4b146c3736eee7795ec9db1903c25490d3c937490cef6dd8"

    /// The `lang` of its vectors. Not a language code, so it never matches one by prefix.
    var code: String { self == .custom ? "x-own:" + (LocalAI.embedder ?? "") : "x-" + rawValue }
    var multilingual: Bool { self == .gemma || self == .qwen || self == .custom }

    var file: String {
        switch self {
        case .minilm: return "all-MiniLM-L6-v2-Q8_0.gguf"
        case .bge: return "bge-small-en-v1.5-q8_0.gguf"
        case .gemma: return "embeddinggemma-2-Q8_0.gguf"
        case .qwen: return "Qwen3-Embedding-0.6B-Q8_0.gguf"
        case .custom: return ""
        }
    }
    var url: URL {
        let path: String
        switch self {
        case .minilm: path = "second-state/All-MiniLM-L6-v2-Embedding-GGUF/resolve/main/"
        case .bge: path = "CompendiumLabs/bge-small-en-v1.5-gguf/resolve/main/"
        case .gemma: path = "ggml-org/embeddinggemma-2-GGUF/resolve/6ea3e3a309d12a4779cfda98b8c19800d2d5da71/"
        case .qwen: path = "Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/main/"
        case .custom: path = ""
        }
        return URL(string: "https://huggingface.co/" + path + file)!
    }
    var sha256: String {
        switch self {
        case .minilm: return "263215c3cadd6e16740741a7624ab4cbb6c8e777688bd5331ecfbf5681c2f8ed"
        case .bge: return "ec38e8da142596baa913124ae50550de284b6916bf59577ef2f0cb9660c2f514"
        case .gemma: return "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135"
        case .qwen: return "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439"
        case .custom: return ""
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
        case .custom: return ""
        }
    }
    var documentPrefix: String { self == .gemma ? "title: none | text: " : "" }
    /// The weakest likeness worth showing. Starting points, not tuned on real libraries.
    /// EmbeddingGemma's is not used on the likeness itself: almost any two texts reach 0.6 with it, so it is
    /// how far a match beats `DeepMedia`'s neutral sentences that counts.
    var floor: Double { self == .minilm ? 0.25 : self == .bge ? 0.55 : judgedByLead ? 0.02 : 0.35 }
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
    /// The switch under the model list. Off means Apple's models, with the download kept.
    static var switchedOn: Bool { UserDefaults.standard.object(forKey: "embedderOn") as? Bool ?? true }
    static var usesApple: Bool { !switchedOn || (active == .custom ? LocalAI.embedder == nil : !anyInstalled) }
    static var ready: Bool {
        guard switchedOn else { return false }
        if active == .custom { return LocalAI.embedder != nil }
        return Assistant.supported && has(active) && Assistant.server() != nil
    }

    private static var mediaPath: URL { folder.appendingPathComponent(EmbeddingModel.mediaFile) }
    static var hasMedia: Bool { FileManager.default.fileExists(atPath: mediaPath.path) }
    /// EmbeddingGemma also looks at pictures and listens to recordings.
    static var deepReady: Bool { ready && active == .gemma && hasMedia }

    @Published var on = Embedder.switchedOn {
        didSet {
            guard on != oldValue else { return }
            UserDefaults.standard.set(on, forKey: "embedderOn")
            refresh()
        }
    }
    @Published private(set) var media = Embedder.hasMedia

    /// The one highlighted in the list. It becomes the active one once it is downloaded.
    @Published var choice = Embedder.active {
        didSet { if installed.contains(choice), Self.active != choice { use(choice) } }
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
        on = true  // Picking a model switches it on.
        refresh()
    }

    /// Switches search to a model the person runs, or with an empty name back again.
    func useOwn(_ name: String) {
        let defaults = UserDefaults.standard
        if name.isEmpty {
            defaults.removeObject(forKey: "localEmbedder")
            guard Self.active == .custom else { return }
            choice = EmbeddingModel.allCases.first { installed.contains($0) } ?? .bge
            defaults.set(choice.rawValue, forKey: "embedderModel")
            refresh()
        } else {
            defaults.set(name, forKey: "localEmbedder")
            choice = .custom
            use(.custom)
        }
    }

    /// Brings stored data in line with the model now in use.
    private func refresh() {
        stop()
        DispatchQueue.global(qos: .utility).async {
            // Redoes the stored vectors, from the stored text.
            Library.shared.upgradeVectors()
            DeepMedia.shared.catchUp()
        }
    }

    // MARK: Download

    private var task: URLSessionDownloadTask?
    private var watching: NSKeyValueObservation?

    func install() {
        guard Assistant.supported, progress == nil, Assistant.shared.downloading == nil else { return }
        problem = nil
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        // Say so before downloading, not after filling the disk. The largest choice is under 1 GB.
        let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? Int64.max
        guard free > 2_000_000_000 else {
            problem = "Free up some space first. This needs about 2 GB free."
            return
        }
        downloading = choice
        progress = 0
        next()
    }

    private func next() {
        guard let wanted = downloading else { return }
        let runtime = Assistant.server() == nil
        let part = !runtime && Self.has(wanted) && wanted == .gemma && !Self.hasMedia
        if !runtime, Self.has(wanted), !part {
            media = Self.hasMedia
            progress = nil
            downloading = nil
            installed.insert(wanted)
            choice = wanted
            return
        }
        let hash = runtime ? Assistant.runtimeHash : part ? EmbeddingModel.mediaHash : wanted.sha256
        let source = runtime ? Assistant.runtimeURL : part ? EmbeddingModel.mediaURL : wanted.url
        let destination = part ? Self.mediaPath : Self.path(wanted)
        let staged = Self.folder.appendingPathComponent("download.part")
        var made: URLSessionDownloadTask?
        made = URLSession.shared.downloadTask(with: source) { location, response, error in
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
                try? FileManager.default.removeItem(at: destination)
                placed = (try? FileManager.default.moveItem(at: staged, to: destination)) != nil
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
        if gone == .gemma {
            try? FileManager.default.removeItem(at: Self.mediaPath)
            media = false
        }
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
    private var lastQuery: (code: String, text: String, vector: [Int8])?
    private var running: EmbeddingModel?
    /// How often the model has been stopped: a request cut off that way says nothing about the file.
    private var stops = 0
    var stopCount: Int {
        state.lock(); defer { state.unlock() }
        return stops
    }

    func stop() {
        state.lock(); defer { state.unlock() }
        stops += 1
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
        // Switched off means off, even for a search asked a moment ago.
        guard Self.ready else { return nil }
        work.lock(); let known = lastQuery; work.unlock()
        if let known, known.code == model.code, known.text == text { return known.vector }
        guard let made = vectors([text], model: model, asQuery: true)?.first else { return nil }
        work.lock(); lastQuery = (model.code, text, made); work.unlock()
        return made
    }

    /// One unit-length vector per text, or nil if the model isn't available. Never call on the main thread.
    func vectors(_ texts: [String], model: EmbeddingModel, asQuery: Bool = false) -> [[Int8]]? {
        guard !Thread.isMainThread, !texts.isEmpty, model == Self.active, Self.ready else { return nil }
        let prefix = asQuery ? model.queryPrefix : model.documentPrefix
        // Kept short enough for the smallest model. EmbeddingGemma has room for a whole piece.
        let room = model == .gemma ? 4000 : model == .custom ? 1500 : 600
        var made = send(texts.map { prefix + String($0.prefix(room)) }, model: model)
        if model == .custom {
            // Some small models refuse long pieces; a shorter one is better than none.
            if made == nil { made = send(texts.map { String($0.prefix(400)) }, model: model) }
            LocalAI.shared.searching(worked: made != nil)
        }
        return made
    }

    /// One picture, as JPEG, in the same space as text.
    func vector(picture: Data) -> [Int8]? {
        let url = "data:image/jpeg;base64," + picture.base64EncodedString()
        return askMedia(["type": "image_url", "image_url": ["url": url]])
    }

    /// Up to 30 seconds of sound, as a WAV file.
    func vector(sound: Data) -> [Int8]? {
        askMedia(["type": "input_audio", "input_audio": ["data": sound.base64EncodedString(), "format": "wav"]])
    }

    private func askMedia(_ part: [String: Any]) -> [Int8]? {
        guard !Thread.isMainThread, Self.deepReady else { return nil }
        return send([["content": [part]]], model: .gemma)?.first
    }

    private func send(_ inputs: [Any], model: EmbeddingModel) -> [[Int8]]? {
        work.lock(); defer { work.unlock() }
        var request: URLRequest
        if model == .custom {
            guard let name = LocalAI.embedder, !LocalAI.isRemote(name),
                  let made = LocalAI.request("/v1/embeddings", ["model": name, "input": inputs]) else { return nil }
            request = made
        } else {
            guard start(model) else { return nil }
            request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/embeddings")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["input": inputs])
        }
        request.timeoutInterval = 180
        guard let data = Self.fetch(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]], rows.count == inputs.count else { return nil }
        let out: [[Int8]] = rows.compactMap { row in
            guard let numbers = row["embedding"] as? [NSNumber] else { return nil }
            let raw = numbers.map(\.doubleValue)
            let length = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard length > 0 else { return nil }
            return raw.map { Int8(max(-127, min(127, ($0 / length * 127).rounded()))) }
        }
        return out.count == inputs.count ? out : nil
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
        let stoppedBefore = stopCount
        let made = Process()
        made.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Pictures are sized before they are sent (`DeepMedia.sized`), so the server takes them as they are.
        let projector = model == .gemma && Self.hasMedia
            ? ["--mmproj", Self.mediaPath.path, "--image-min-tokens", "1", "--image-max-tokens", "1120"] : []
        made.arguments = ["-c", Assistant.guardScript, server.path, "-m", Self.path(model).path,
                          "--host", "127.0.0.1", "--port", "\(port)", "--api-key", key,
                          "--embedding", "--pooling", model.pooling,
                          "-c", "\(model.context)", "-b", "\(model.context)", "-ub", "\(model.context)",
                          "-np", "1", "--cache-ram", "0"] + projector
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
        // Stopped by the switch while loading is not a failure to start.
        if stopCount == stoppedBefore { failed = Date() }
        return false
    }
}

/// With EmbeddingGemma in use, goes through indexed photos, videos and recordings so they can be
/// found by description. It adds to the index and never re-reads text.
final class DeepMedia {
    static let shared = DeepMedia()

    struct Moment {
        let kind: ChunkKind
        let time: Double
        let vector: [Int8]
    }

    /// Image budgets, frame and sound sampling follow DigUp (MIT, github.com/ARahim3/digup).
    /// Raise `recipe` when a change here should make files be read again.
    private static let recipe = 2
    private static let photoTokens = 280, screenshotTokens = 280, frameTokens = 70
    private static let frameEvery = 3.0, mostFrames = 300
    private static let window = 30.0, hop = 25.0, longestSound = 3600.0

    /// Sentences that describe nothing in particular. A match must beat these.
    private static let neutral = ["a photo", "an image", "a document", "a screenshot", "a sound", "a recording", "something", "text"]
    private let running = NSLock()
    private let cache = NSLock()
    private var baseline: [[Int8]] = []
    private var baselineCode = ""

    /// The query and the neutral sentences as vectors. Call off the main thread.
    func query(_ words: String) -> (query: [Int8], baseline: [[Int8]])? {
        let model = Embedder.active
        guard Embedder.ready, model.judgedByLead,
              let asked = Embedder.shared.query(words, model: model) else { return nil }
        cache.lock(); defer { cache.unlock() }
        if baselineCode != model.code { baseline = []; baselineCode = model.code }
        if baseline.isEmpty { baseline = Embedder.shared.vectors(Self.neutral, model: model, asQuery: true) ?? [] }
        return baseline.isEmpty ? nil : (asked, baseline)
    }

    func catchUp() {
        guard Indexer.on, Onboarding.completed, Embedder.deepReady, running.try() else { return }
        let began = Embedder.shared.stopCount
        defer {
            running.unlock()
            Embedder.shared.report(nil)
            // The switch was flipped during this pass: go round again for anything it cut off.
            if Embedder.shared.stopCount != began {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { self.catchUp() }
            }
        }
        // Pictures and sound read the old way are read once more.
        if UserDefaults.standard.integer(forKey: "deepRecipe") < Self.recipe {
            Library.shared.clearDeep()
            UserDefaults.standard.set(Self.recipe, forKey: "deepRecipe")
        }
        var last: Int64 = 0
        while Embedder.deepReady {
            let batch = Library.shared.deepPending(after: last)
            guard let end = batch.last?.id else { return }
            for file in batch {
                while Indexer.userPaused || ProcessInfo.processInfo.isLowPowerModeEnabled
                        || ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical {
                    Thread.sleep(forTimeInterval: 5)
                }
                guard Embedder.deepReady else { return }
                let stopped = Embedder.shared.stopCount
                let done = autoreleasepool { () -> Bool in
                    guard let moments = read(URL(fileURLWithPath: file.path)) else { return false }
                    Library.shared.addDeep(file: file.id, moments: moments)
                    return true
                }
                if !done, Embedder.shared.stopCount == stopped {
                    // If the model still answers, the file is the problem: leave it. If not, stop for now.
                    guard Embedder.shared.vectors(["ok"], model: .gemma) != nil else { return }
                    Library.shared.addDeep(file: file.id, moments: [])
                }
            }
            last = end
        }
    }

    /// Nil if the model failed, so the file is tried again. Empty if there is nothing to see or hear.
    private func read(_ url: URL) -> [Moment]? {
        let ext = url.pathExtension.lowercased()
        let video = Extractor.videos.contains(ext), image = Extractor.images.contains(ext)
        guard video || image || Extractor.sounds.contains(ext), FileManager.default.fileExists(atPath: url.path),
              !SourceIndex.isExcluded(url.path, SourceIndex.excluded),
              !Indexer.wholeMac || Indexer.inHome(url.path) else { return [] }
        Embedder.shared.report("EmbeddingGemma is reading \(url.lastPathComponent)")
        var out: [Moment] = []
        if image {
            let screenshot = url.lastPathComponent.lowercased().hasPrefix("screen") || ext == "png"
            let tokens = screenshot ? Self.screenshotTokens : Self.photoTokens
            guard Extractor.looksAtPictures, Sight.enabled, let picture = Extractor.thumbnail(url, maxSide: 2048),
                  let fitted = Self.sized(picture, tokens: tokens), let data = Self.jpeg(fitted) else { return [] }
            guard let vector = Embedder.shared.vector(picture: data) else { return nil }
            return [Moment(kind: .label, time: 0, vector: vector)]
        }
        let asset = AVURLAsset(url: url)
        let length = CMTimeGetSeconds(asset.duration)
        guard length.isFinite, length > 0 else { return [] }
        if video, Extractor.looksAtPictures, Sight.enabled {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1024, height: 1024)
            // A frame every few seconds. One that looks like the last one kept is skipped.
            let step = max(Self.frameEvery, length / Double(Self.mostFrames))
            var time = min(0.5, length / 2)
            var last: UInt64?
            while time < length {
                let ok = autoreleasepool { () -> Bool in
                    guard let frame = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil) else { return true }
                    let look = Self.hash(frame)
                    if let last, (look ^ last).nonzeroBitCount <= 4 { return true }
                    guard let fitted = Self.sized(frame, tokens: Self.frameTokens), let data = Self.jpeg(fitted) else { return true }
                    guard let vector = Embedder.shared.vector(picture: data) else { return false }
                    last = look
                    out.append(Moment(kind: .frame, time: time, vector: vector))
                    return true
                }
                if !ok { return nil }
                time += step
            }
        }
        // Sound in 30-second pieces that overlap, so words cut by one edge are whole in the next.
        var start = 0.0
        while start < min(length, Self.longestSound) {
            // What is left is already inside the piece before.
            if start > 0, length - start <= Self.window - Self.hop + 2 { break }
            if let wav = Self.wav(asset, from: start, seconds: Self.window) {
                guard let vector = Embedder.shared.vector(sound: wav) else { return nil }
                out.append(Moment(kind: .heard, time: start, vector: vector))
            }
            start += Self.hop
        }
        return out
    }

    /// The size the model was trained on: it fills the token budget, and each side is a multiple of 48.
    private static func sized(_ image: CGImage, tokens: Int) -> CGImage? {
        let width = Double(image.width), height = Double(image.height)
        guard width > 0, height > 0 else { return nil }
        let factor = (Double(tokens * 9 * 16 * 16) / (width * height)).squareRoot()
        let wide = max(48, min(tokens * 48, Int(factor * width / 48) * 48))
        let high = max(48, min(tokens * 48, Int(factor * height / 48) * 48))
        guard let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Clear parts of a picture read as white, not black.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
        return context.makeImage()
    }

    /// 64 bits that stay nearly the same while the picture does: which of 8×8 squares are brighter than average.
    private static func hash(_ image: CGImage) -> UInt64 {
        var pixels = [UInt8](repeating: 0, count: 64)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let mean = pixels.reduce(0) { $0 + Int($1) } / 64
        return pixels.enumerated().reduce(0) { Int($1.element) > mean ? $0 | 1 << UInt64($1.offset) : $0 }
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    /// 16 kHz mono, as the model expects. Nil for silence or a file with no sound.
    private static func wav(_ asset: AVURLAsset, from: Double, seconds: Double) -> Data? {
        guard let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                                       duration: CMTime(seconds: seconds, preferredTimescale: 600))
        guard reader.startReading() else { return nil }
        var pcm = Data()
        while pcm.count < Int(seconds) * 32000, let sample = output.copyNextSampleBuffer(),
              let block = CMSampleBufferGetDataBuffer(sample) {
            var piece = Data(count: CMBlockBufferGetDataLength(block))
            let count = piece.count
            _ = piece.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }
            pcm.append(piece)
        }
        reader.cancelReading()
        // At least half a second, and not near silence (about -50 dB).
        let loud = pcm.withUnsafeBytes { raw -> Bool in
            let samples = raw.bindMemory(to: Int16.self)
            let power = samples.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) }
            return power / Double(max(samples.count, 1)) > 0.003 * 0.003
        }
        guard pcm.count >= 16000, loud else { return nil }
        func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var file = Data("RIFF".utf8) + number(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
        file += number(UInt32(16)) + number(UInt16(1)) + number(UInt16(1)) + number(UInt32(16000))
        file += number(UInt32(32000)) + number(UInt16(2)) + number(UInt16(16))
        file += Data("data".utf8) + number(UInt32(pcm.count)) + pcm
        return file
    }
}
