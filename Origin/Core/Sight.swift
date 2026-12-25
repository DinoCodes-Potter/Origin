import CoreML
import CoreVideo
import Foundation
import Vision

/// The bundled picture model (TinyCLIP). It places pictures and sentences in the same space,
/// so "a dog on a beach" finds that photo even when no label or text says so. Runs on this Mac only.
final class Sight {
    static let shared = Sight()
    /// Change when the model changes, so pictures are read again.
    static let version = "c1"

    static var enabled: Bool { UserDefaults.standard.object(forKey: "librarySight") as? Bool ?? true }

    private static var folder: URL? { Bundle.main.resourceURL?.appendingPathComponent("Models") }

    /// Cheap: only asks whether the model was shipped in the app.
    static var bundled: Bool {
        guard let folder else { return false }
        return ["OriginVision", "OriginText"].allSatisfy { name in
            ["mlmodelc", "mlpackage"].contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + "." + $0).path) }
        }
    }

    private let visionLock = NSLock()
    private var vision: MLModel?

    private let textLock = NSLock()
    private var text: MLModel?
    private var tokenizer: ClipTokenizer?
    private var baseline: [Float] = []
    private var cache: [String: [Float]] = [:]

    /// Compiles a model on first launch and keeps the result, so later launches load at once.
    private static func load(_ name: String) -> MLModel? {
        guard let folder else { return nil }
        let manager = FileManager.default
        let configuration = MLModelConfiguration()
        // Leaving the GPU out avoids a second copy of the weights. The small text half runs fine on the CPU.
        #if arch(arm64)
        configuration.computeUnits = name == "OriginText" ? .cpuOnly : .cpuAndNeuralEngine
        #else
        configuration.computeUnits = name == "OriginText" ? .cpuOnly : .all
        #endif
        let shipped = folder.appendingPathComponent(name + ".mlmodelc")
        if manager.fileExists(atPath: shipped.path) { return try? MLModel(contentsOf: shipped, configuration: configuration) }
        let cache = Library.folder.appendingPathComponent("Models")
        let kept = cache.appendingPathComponent("\(name)-\(version).mlmodelc")
        if let model = try? MLModel(contentsOf: kept, configuration: configuration) { return model }
        do {
            let made = try MLModel.compileModel(at: folder.appendingPathComponent(name + ".mlpackage"))
            try manager.createDirectory(at: cache, withIntermediateDirectories: true)
            try? manager.removeItem(at: kept)
            try manager.moveItem(at: made, to: kept)
            return try MLModel(contentsOf: kept, configuration: configuration)
        } catch {
            NSLog("Origin: could not load \(name): \(error)")
            return nil
        }
    }

    private static func numbers(_ output: MLFeatureProvider) -> [Float]? {
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue, array.count > 0 else { return nil }
        return (0..<array.count).map { array[$0].floatValue }
    }

    /// The picture as 512 bytes. Call off the main thread.
    func look(_ image: CGImage) -> [Int8]? {
        visionLock.lock(); defer { visionLock.unlock() }
        if vision == nil { vision = Self.load("OriginVision") }
        guard let vision, let wanted = vision.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let value = try? MLFeatureValue(cgImage: image, constraint: wanted,
                                              options: [.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue]),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": value]),
              let output = try? vision.prediction(from: input),
              let vector = Self.numbers(output) else { return nil }
        return SightMatch.pack(vector)
    }

    /// Indexing is done: give the memory back.
    func rest() {
        visionLock.lock(); vision = nil; visionLock.unlock()
    }

    /// Only while `textLock` is held.
    private func encode(_ sentence: String) -> [Float]? {
        guard let text, let tokenizer,
              let array = try? MLMultiArray(shape: [1, NSNumber(value: ClipTokenizer.length)], dataType: .int32) else { return nil }
        for (i, token) in tokenizer.tokens(sentence).enumerated() { array[i] = NSNumber(value: token) }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["tokens": MLFeatureValue(multiArray: array)]),
              let output = try? text.prediction(from: input) else { return nil }
        return Self.numbers(output)
    }

    /// The query and the neutral baseline. Loads the text model if needed, so call off the main thread.
    func query(_ words: String) -> (query: [Float], baseline: [Float])? {
        guard Self.enabled, Self.bundled else { return nil }
        textLock.lock(); defer { textLock.unlock() }
        let sentence = SightMatch.prompt(words)
        if let known = cache[sentence], !baseline.isEmpty { return (known, baseline) }
        if text == nil {
            if let folder = Self.folder { tokenizer = ClipTokenizer(merges: folder.appendingPathComponent("merges.txt")) }
            text = Self.load("OriginText")
        }
        if baseline.isEmpty {
            let neutral = SightMatch.neutral.compactMap(encode)
            guard neutral.count == SightMatch.neutral.count else { return nil }
            baseline = neutral[0].indices.map { i in neutral.reduce(Float(0)) { $0 + $1[i] } / Float(neutral.count) }
        }
        guard let vector = encode(sentence) else { return nil }
        if cache.count > 200 { cache = [:] }
        cache[sentence] = vector
        return (vector, baseline)
    }

    /// Frees the text model and its word list. Both load again on the next search that needs them.
    func relax() {
        textLock.lock(); text = nil; tokenizer = nil; textLock.unlock()
    }
}
