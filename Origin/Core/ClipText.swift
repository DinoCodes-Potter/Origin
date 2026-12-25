import Foundation

/// The plain-Swift half of picture search: turning words into the model's tokens, and deciding what counts as a match.
struct ClipTokenizer {
    private let ranks: [String: Int]
    private let vocabulary: [String: Int32]
    private let bytes: [Character]
    private static let start: Int32 = 49406, end: Int32 = 49407
    static let length = 77
    private static let pattern = try! NSRegularExpression(pattern: "'s|'t|'re|'ve|'m|'ll|'d|\\p{L}+|\\p{N}|[^\\s\\p{L}\\p{N}]+")

    init?(merges file: URL) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        // Every byte gets a visible stand-in character, in the order the model was trained with.
        let visible = Array(33...126) + Array(161...172) + Array(174...255)
        var map = [UInt32](repeating: 0, count: 256)
        for b in visible { map[b] = UInt32(b) }
        var next: UInt32 = 256
        var order = visible
        for b in 0..<256 where !visible.contains(b) {
            map[b] = next
            next += 1
            order.append(b)
        }
        bytes = map.map { Character(Unicode.Scalar($0)!) }

        var words = order.map { String(Character(Unicode.Scalar(map[$0])!)) }
        words += words.map { $0 + "</w>" }
        var ranks: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: " ")
            guard pair.count == 2 else { continue }
            ranks[String(line)] = ranks.count
            words.append(String(pair[0]) + String(pair[1]))
        }
        guard ranks.count == 48894 else { return nil }
        self.ranks = ranks
        // Keys are compared byte for byte: every symbol here is a single scalar, so none combine.
        var vocabulary: [String: Int32] = [:]
        for (index, word) in words.enumerated() { vocabulary[word] = Int32(index) }
        self.vocabulary = vocabulary
    }

    private func merge(_ word: [String]) -> [String] {
        var parts = word
        while parts.count > 1 {
            var best = Int.max, at = -1
            for i in 0..<parts.count - 1 {
                if let rank = ranks[parts[i] + " " + parts[i + 1]], rank < best { best = rank; at = i }
            }
            if at < 0 { break }
            let first = parts[at], second = parts[at + 1]
            var joined: [String] = []
            var i = 0
            while i < parts.count {
                if i < parts.count - 1, parts[i] == first, parts[i + 1] == second {
                    joined.append(first + second)
                    i += 2
                } else {
                    joined.append(parts[i])
                    i += 1
                }
            }
            parts = joined
        }
        return parts
    }

    /// Always 77 numbers: start, the words, end, then zeros.
    func tokens(_ text: String) -> [Int32] {
        let clean = text.precomposedStringWithCanonicalMapping.lowercased()
        var out: [Int32] = [Self.start]
        // Cut as NSString: vowel marks in some scripts split a Swift character, and those pieces must not be lost.
        let whole = clean as NSString
        for match in Self.pattern.matches(in: clean, range: NSRange(location: 0, length: whole.length)) {
            var parts = whole.substring(with: match.range).utf8.map { String(bytes[Int($0)]) }
            parts[parts.count - 1] += "</w>"
            out += merge(parts).compactMap { vocabulary[$0] }
        }
        out = Array(out.prefix(Self.length - 1)) + [Self.end]
        return out + [Int32](repeating: 0, count: Self.length - out.count)
    }
}

enum SightMatch {
    /// Sentences that describe nothing in particular. A picture must fit the query clearly better than these.
    static let neutral = ["a photo", "an image", "a picture of something", "a document", "a screenshot", "a pattern", "an object", "text"]
    /// Set by testing on sample pictures. Raise `lead` for fewer wrong results, lower it to find more.
    static let floor: Float = 0.20, lead: Float = 0.03

    /// The model was taught on captions, so ask in the form of one.
    static func prompt(_ query: String) -> String {
        var text = query.lowercased().replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
        for opening in ["a ", "an ", "the "] where text.hasPrefix(opening + "photo of ") || text.hasPrefix(opening + "picture of ") || text.hasPrefix(opening + "image of ") {
            text.removeFirst(opening.count)
        }
        for opening in ["photo of ", "photos of ", "picture of ", "pictures of ", "image of ", "images of "] where text.hasPrefix(opening) {
            text.removeFirst(opening.count)
            break
        }
        // "colorful buttons photo" asks for the same thing as "photo of colorful buttons".
        for ending in [" photo", " photos", " picture", " pictures", " image", " images", " pic", " pics"] where text.hasSuffix(ending) {
            text.removeLast(ending.count)
            break
        }
        return "a photo of " + text
    }

    /// One signed byte per number keeps a large photo library small.
    static func pack(_ vector: [Float]) -> [Int8] {
        let length = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return [] }
        return vector.map { Int8(max(-127, min(127, ($0 / length * 127).rounded()))) }
    }

    /// nil when the picture doesn't match; otherwise how far it stands above the neutral sentences.
    static func score(picture: UnsafeBufferPointer<Int8>, query: [Float], baseline: [Float]) -> Float? {
        guard picture.count == query.count, picture.count == baseline.count else { return nil }
        var fit: Float = 0, usual: Float = 0
        for i in 0..<query.count {
            let value = Float(picture[i])
            fit += value * query[i]
            usual += value * baseline[i]
        }
        fit /= 127
        usual /= 127
        return fit >= floor && fit - usual >= lead ? fit - usual : nil
    }
}

extension SightMatch {
    /// How alike two packed pictures are, 1 being identical.
    static func alike(_ a: [Int8], _ b: [Int8]) -> Float {
        guard a.count == b.count else { return 0 }
        var sum: Int32 = 0
        for i in a.indices { sum &+= Int32(a[i]) &* Int32(b[i]) }
        return Float(sum) / (127 * 127)
    }
}
