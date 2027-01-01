import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Speech
import Vision

/// Reads one file into searchable pieces, each remembering where it came from.
enum Extractor {
    static let images: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "bmp", "gif", "dng", "raw", "cr2", "nef", "arw"]
    static let videos: Set<String> = ["mp4", "mov", "m4v"]
    static let sounds: Set<String> = ["mp3", "m4a", "wav", "aac", "aif", "aiff", "caf", "flac", "ogg", "opus", "m4b"]
    private static let packed: Set<String> = ["rtf", "doc", "docx", "odt", "pptx", "xlsx", "sqlite", "sqlite3", "db", "plist", "zip", "tar", "gz", "tgz"]

    private static let maxChunks = 3000
    private static let piece = 700

    static var looksAtPictures: Bool { UserDefaults.standard.object(forKey: "librarySee") as? Bool ?? true }
    static var sees: Bool { looksAtPictures && Sight.enabled && Sight.bundled }
    static var listens: Bool {
        UserDefaults.standard.bool(forKey: "mediaSearch") && SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    /// `keepGoing` is polled between pages and frames. A nil result means "stopped, try again later".
    static func chunks(for url: URL, size: Int64, keepGoing: () -> Bool) -> [Chunk]? {
        let ext = url.pathExtension.lowercased()
        var out: [Chunk] = []
        // With the whole Mac chosen, the system's thousands of pictures and clips are found by name only.
        if Indexer.wholeMac, !Indexer.inHome(url.path), images.contains(ext) || videos.contains(ext) || sounds.contains(ext) { return [] }
        if ext == "pdf" {
            guard size < 300_000_000 else { return [] }
            out = pdf(url, keepGoing: keepGoing)
        } else if images.contains(ext) {
            guard size < 100_000_000, looksAtPictures else { return [] }
            out = picture(url)
        } else if videos.contains(ext) {
            if looksAtPictures { out = video(url, keepGoing: keepGoing) }
            if listens, keepGoing() { out += speech(url, keepGoing: keepGoing) }
        } else if sounds.contains(ext) {
            out = tags(url)
            if listens, keepGoing() { out += speech(url, keepGoing: keepGoing) }
        } else if packed.contains(ext) {
            guard size < 30_000_000, let data = TextReader.data(url) else { return [] }
            out = split(String(decoding: data.prefix(1_500_000), as: UTF8.self), kind: .text, locator: 0)
        } else {
            guard size > 0, size < 2_000_000, let handle = try? FileHandle(forReadingFrom: url) else { return [] }
            defer { try? handle.close() }
            // Read, never mapped: a mapped file that shrinks would crash the app.
            guard let data = try? handle.readToEnd(), !data.prefix(4096).contains(0) else { return [] }
            out = lines(String(decoding: data, as: UTF8.self))
        }
        guard keepGoing() else { return nil }
        return Array(out.prefix(maxChunks))
    }

    // MARK: Text

    /// Splits on word boundaries so no word is cut in two.
    private static func split(_ text: String, kind: ChunkKind, locator: Double) -> [Chunk] {
        var out: [Chunk] = []
        var current = ""
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            if !current.isEmpty, current.utf8.count + word.utf8.count > piece {
                out.append(Chunk(kind: kind, locator: locator, text: current))
                current = ""
                if out.count >= maxChunks { return out }
            }
            if !current.isEmpty { current += " " }
            current += word.prefix(200)
        }
        if !current.isEmpty { out.append(Chunk(kind: kind, locator: locator, text: current)) }
        return out
    }

    /// Text and code keep their line numbers.
    private static func lines(_ text: String) -> [Chunk] {
        var out: [Chunk] = []
        var current: [Substring] = []
        var bytes = 0
        var first = 1
        var number = 0
        func flush() {
            let body = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { out.append(Chunk(kind: .text, locator: Double(first), text: String(body.prefix(4000)))) }
            current = []
            bytes = 0
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            number += 1
            if current.isEmpty { first = number }
            current.append(line)
            bytes += line.utf8.count
            if bytes > piece || current.count >= 30 { flush() }
            if out.count >= maxChunks { return out }
        }
        flush()
        return out
    }

    // MARK: PDF

    /// Each page keeps its number. A page with no text of its own is read as a picture.
    private static func pdf(_ url: URL, keepGoing: () -> Bool) -> [Chunk] {
        guard let document = PDFDocument(url: url), !document.isLocked else { return [] }
        var out: [Chunk] = []
        var scanned = 0
        for index in 0..<min(document.pageCount, 1500) {
            if !keepGoing() || out.count >= maxChunks { break }
            autoreleasepool {
                guard let page = document.page(at: index) else { return }
                var text = page.string ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20, scanned < 200, looksAtPictures,
                   let image = render(page) {
                    scanned += 1
                    text = recognise(image).map { $0.text }.joined(separator: " ")
                }
                out += split(text, kind: .page, locator: Double(index))
            }
        }
        return out
    }

    static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = 2000 / max(bounds.width, bounds.height)
        let turned = page.rotation % 180 != 0
        let width = (turned ? bounds.height : bounds.width) * scale
        let height = (turned ? bounds.width : bounds.height) * scale
        let picture = page.thumbnail(of: NSSize(width: width, height: height), for: .mediaBox)
        return picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // MARK: Pictures

    /// Recognised lines with their boxes (0...1, origin bottom left).
    static func recognise(_ image: CGImage) -> [(text: String, box: CGRect, candidate: VNRecognizedText)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { ($0.string, observation.boundingBox, $0) }
        }
    }

    private static func labels(_ image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).filter { $0.confidence > 0.15 }.prefix(15)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    /// The colours that cover a fair part of the picture, so "red lighthouse" can match.
    private static func colours(_ image: CGImage) -> [String] {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        var count: [String: Int] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), spread = high - low
            var name: String
            if high < 0.18 { name = "black" }
            else if spread / high < 0.18 { name = high > 0.82 ? "white" : "gray" }
            else {
                var hue: Double
                if high == r { hue = (g - b) / spread }
                else if high == g { hue = 2 + (b - r) / spread }
                else { hue = 4 + (r - g) / spread }
                hue *= 60
                if hue < 0 { hue += 360 }
                switch hue {
                case ..<15, 340...: name = "red"
                case ..<45: name = high < 0.6 ? "brown" : "orange"
                case ..<70: name = "yellow"
                case ..<170: name = "green"
                case ..<255: name = "blue"
                case ..<290: name = "purple"
                default: name = "pink"
                }
            }
            count[name, default: 0] += 1
        }
        return count.filter { $0.value > side * side / 9 }.sorted { $0.value > $1.value }.map { $0.key }
    }

    static func thumbnail(_ url: URL, maxSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxSide] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func picture(_ url: URL) -> [Chunk] {
        guard let image = thumbnail(url, maxSide: 2400) else { return [] }
        var about = labels(image) + colours(image)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
               let model = tiff[kCGImagePropertyTIFFModel] as? String { about.append(model) }
            if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String { about.append(String(taken.prefix(4))) }
        }
        var out: [Chunk] = []
        let sight = sees ? Sight.shared.look(image) : nil
        if !about.isEmpty || sight != nil { out.append(Chunk(kind: .label, locator: 0, text: about.joined(separator: " "), sight: sight)) }
        out += split(recognise(image).map { $0.text }.joined(separator: " "), kind: .text, locator: 0)
        return out
    }

    // MARK: Video and sound

    private static func video(_ url: URL, keepGoing: () -> Bool) -> [Chunk] {
        let asset = AVURLAsset(url: url)
        let length = CMTimeGetSeconds(blocking { try await asset.load(.duration) } ?? .zero)
        guard length.isFinite, length > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        // Every 2 seconds, stretched for long films so no video takes more than 400 frames.
        let step = max(2.0, length / 400)
        var out: [Chunk] = []
        var previous = ""
        var viewed: [Int8] = []
        var time = min(0.5, length / 2)
        while time < length, keepGoing() {
            autoreleasepool {
                let at = CMTime(seconds: time, preferredTimescale: 600)
                guard let frame = try? generator.copyCGImage(at: at, actualTime: nil) else { return }
                let seen = (labels(frame) + colours(frame) + recognise(frame).map { $0.text }).joined(separator: " ")
                let sight = sees ? Sight.shared.look(frame) : nil
                let changed = sight.map { SightMatch.alike($0, viewed) < 0.93 } ?? false
                // A still scene is recorded once, at the moment it starts.
                if changed || (!seen.isEmpty && seen != previous) {
                    out.append(Chunk(kind: .frame, locator: time, text: String(seen.prefix(1500)), sight: sight))
                    previous = seen
                    viewed = sight ?? viewed
                }
            }
            time += step
        }
        return out
    }

    /// Name, folder and any saved title or artist, so every recording can be found,
    /// with or without tags or transcription.
    private static func tags(_ url: URL) -> [Chunk] {
        let asset = AVURLAsset(url: url)
        let saved: [String] = blocking {
            var found: [String] = []
            for item in try await asset.load(.commonMetadata) {
                guard let key = item.commonKey,
                      [.commonKeyTitle, .commonKeyArtist, .commonKeyAlbumName, .commonKeyType].contains(key),
                      let value = try await item.load(.stringValue) else { continue }
                found.append(value)
            }
            return found
        } ?? []
        let name = url.deletingPathExtension().lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "_-.")).joined(separator: " ")
        var words = ["audio recording sound", name, url.deletingLastPathComponent().lastPathComponent]
        if !saved.isEmpty { words += ["song music"] + saved }
        return [Chunk(kind: .label, locator: 0, text: words.joined(separator: " "))]
    }

    /// On-device only. Returns roughly ten-second pieces with their start times.
    private static func speech(_ url: URL, keepGoing: () -> Bool) -> [Chunk] {
        let asset = AVURLAsset(url: url)
        // Speech throws an exception, which Swift can't catch, on a video with no sound.
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition,
              blocking({ try await asset.loadTracks(withMediaType: .audio) })?.isEmpty == false else { return [] }
        recognizer.queue = OperationQueue()
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var heard: [Int: (Double, String)] = [:]  // tenths of a second -> word
        var latest: [SFTranscriptionSegment] = []
        func keep(_ segments: [SFTranscriptionSegment]) {
            for s in segments where !s.substring.isEmpty { heard[Int(s.timestamp * 10)] = (s.timestamp, s.substring) }
        }
        let task = recognizer.recognitionTask(with: request) { result, error in
            lock.lock()
            if let result {
                latest = result.bestTranscription.segments
                // On-device recognition starts afresh after a long pause, so save each finished utterance.
                if result.speechRecognitionMetadata != nil || result.isFinal { keep(latest) }
            }
            lock.unlock()
            if error != nil || result?.isFinal == true { done.signal() }
        }
        let length = CMTimeGetSeconds(blocking { try await asset.load(.duration) } ?? .zero)
        let patience = max(120, length.isFinite ? length : 0)
        // Waited for in short steps, so Pause doesn't have to sit out a long recording.
        let end = DispatchTime.now() + patience
        while done.wait(timeout: .now() + 0.25) == .timedOut {
            if DispatchTime.now() >= end || !keepGoing() { task.cancel(); break }
        }
        lock.lock(); defer { lock.unlock() }
        if heard.isEmpty { keep(latest) }
        var out: [Chunk] = []
        var start = 0.0
        var words: [String] = []
        for (time, word) in heard.values.sorted(by: { $0.0 < $1.0 }) {
            if words.isEmpty { start = time }
            words.append(word)
            if time - start > 10 {
                out.append(Chunk(kind: .speech, locator: start, text: words.joined(separator: " ")))
                words = []
            }
        }
        if !words.isEmpty { out.append(Chunk(kind: .speech, locator: start, text: words.joined(separator: " "))) }
        return out
    }
}

// MARK: - Waiting

private final class Answer<T>: @unchecked Sendable {
    var value: T?
}

/// Waits for an async load, for the indexing code that already runs on its own background threads.
/// Never call it on the main thread or from inside a Task. Gives nil if the load fails or takes too long.
func blocking<T>(_ work: @escaping @Sendable () async throws -> T) -> T? {
    let answer = Answer<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        answer.value = try? await work()
        done.signal()
    }
    guard done.wait(timeout: .now() + 60) == .success else { return nil }
    return answer.value
}
