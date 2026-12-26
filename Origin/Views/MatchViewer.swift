import AppKit
import AVKit
import PDFKit
import SwiftUI

/// Opens a file at the place that matched: the page, the second or the line.
enum MatchViewer {
    private static var window: NSWindow?
    private static var player: AVPlayer?
    private static var closeWatch: NSObjectProtocol?

    static func show(_ url: URL, hit: LibraryHit?, words: [String]) {
        player?.pause()
        player = nil
        let made: NSWindow
        if let window {
            made = window
        } else {
            made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
                            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.center()
            window = made
            // Sound must not carry on after the window is shut.
            closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made, queue: .main) { _ in
                player?.pause()
                player = nil
                window?.contentView = NSView()
            }
        }
        made.title = url.lastPathComponent + (hit.map { "  ·  " + $0.place } ?? "")
        let ext = url.pathExtension.lowercased()
        let view: AnyView
        if ext == "pdf" {
            view = AnyView(PDFMatch(url: url, page: hit?.kind == .page ? Int(hit?.locator ?? 0) : nil, words: words))
        } else if Extractor.videos.contains(ext) || Extractor.sounds.contains(ext) {
            let playing = AVPlayer(url: url)
            player = playing
            let start = (hit?.kind == .frame || hit?.kind == .speech || hit?.kind == .heard) ? hit?.locator ?? 0 : 0
            view = AnyView(MediaMatch(url: url, player: playing, start: start, words: words, video: Extractor.videos.contains(ext)))
        } else if Extractor.images.contains(ext) {
            view = AnyView(ImageMatch(url: url, words: words))
        } else {
            view = AnyView(TextMatch(url: url, line: hit?.kind == .text ? Int(hit?.locator ?? 0) : 0, words: words))
        }
        made.contentView = NSHostingView(rootView: view.themedWindow())
        made.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - PDF

private struct PDFMatch: NSViewRepresentable {
    let url: URL
    let page: Int?
    let words: [String]

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        guard let document = PDFDocument(url: url) else { return view }
        view.document = document
        var found: [PDFSelection] = []
        for word in words where word.count >= 2 {
            found += document.findString(word, withOptions: [.caseInsensitive, .diacriticInsensitive]).prefix(300)
        }
        for selection in found { selection.color = NSColor.systemYellow.withAlphaComponent(0.6) }
        view.highlightedSelections = found.isEmpty ? nil : found
        let target = page ?? found.first?.pages.first.map { document.index(for: $0) }
        if let target, let shown = document.page(at: target) {
            // A scan has no text to select, so find the words in its picture.
            if found.allSatisfy({ !$0.pages.contains(shown) }) { markScan(shown) }
            DispatchQueue.main.async { view.go(to: shown) }
        }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}

    /// Marks live only in this window; the file is not saved.
    private func markScan(_ page: PDFPage) {
        guard page.rotation == 0, let image = Extractor.render(page) else { return }
        let bounds = page.bounds(for: .mediaBox)
        for line in Extractor.recognise(image) {
            for word in words {
                guard let range = line.text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]),
                      let box = try? line.candidate.boundingBox(for: range)?.boundingBox else { continue }
                let rect = CGRect(x: bounds.minX + box.minX * bounds.width, y: bounds.minY + box.minY * bounds.height,
                                  width: box.width * bounds.width, height: box.height * bounds.height)
                let mark = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                mark.color = NSColor.systemYellow.withAlphaComponent(0.5)
                page.addAnnotation(mark)
            }
        }
    }
}

// MARK: - Video and sound

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

private final class MediaState: ObservableObject {
    struct Frame: Identifiable {
        let id: Int
        let time: Double
        let image: NSImage
    }
    @Published var moments: [Chunk] = []
    @Published var frames: [Frame] = []
    @Published var start = 0.0
    @Published var end = 0.0
    private var loaded = false

    func load(_ url: URL, at time: Double, video: Bool) {
        guard !loaded else { return }
        loaded = true
        start = max(0, time)
        DispatchQueue.global(qos: .userInitiated).async {
            let asset = AVURLAsset(url: url)
            let length = CMTimeGetSeconds(blocking { try await asset.load(.duration) } ?? .zero)
            let all = Library.shared.chunks(of: url.path).filter { ($0.kind == .frame || $0.kind == .speech) && !$0.text.isEmpty }
            DispatchQueue.main.async {
                self.moments = all
                self.end = length.isFinite ? min(length, self.start + 10) : self.start + 10
            }
            guard video, length.isFinite, length > 0 else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 240, height: 240)
            for i in 0..<10 {
                let at = length * (Double(i) + 0.5) / 10
                guard let image = try? generator.copyCGImage(at: CMTime(seconds: at, preferredTimescale: 600), actualTime: nil) else { continue }
                let frame = Frame(id: i, time: at, image: NSImage(cgImage: image, size: .zero))
                DispatchQueue.main.async { self.frames.append(frame) }
            }
        }
    }
}

private struct MediaMatch: View {
    let url: URL
    let player: AVPlayer
    let start: Double
    let words: [String]
    let video: Bool
    @StateObject private var state = MediaState()

    private var now: Double {
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : 0
    }

    private func seek(_ time: Double) {
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func matching(_ chunk: Chunk) -> Bool {
        words.contains { chunk.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    var body: some View {
        VStack(spacing: 8) {
            PlayerSurface(player: player)
                .frame(minHeight: video ? 280 : 60, maxHeight: video ? .infinity : 60)
            if !state.frames.isEmpty {
                HStack(spacing: 2) {
                    ForEach(state.frames) { frame in
                        Button { seek(frame.time) } label: {
                            Image(nsImage: frame.image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 54)
                        }
                        .buttonStyle(.plain).help(LibraryHit.clock(frame.time))
                    }
                }
            }
            if video {
                HStack {
                    Button("Set In") { state.start = now; if state.end <= now { state.end = now + 5 } }
                    Button("Set Out") { if now > state.start { state.end = now } }
                    Text("\(LibraryHit.clock(state.start)) to \(LibraryHit.clock(state.end))").monospacedDigit()
                    Spacer()
                    Button("Save Clip…") { ClipExport.save(url, from: state.start, to: state.end) }
                    Menu("Send to Editor") {
                        Button("Final Cut Pro or DaVinci Resolve (FCPXML)…") { ClipExport.fcpxml(url, from: state.start, to: state.end) }
                        Button("Premiere Pro (XML)…") { ClipExport.premiere(url, from: state.start, to: state.end) }
                    }
                    .fixedSize()
                }
                .disabled(state.end <= state.start)
            }
            List {
                ForEach(Array(state.moments.enumerated()), id: \.offset) { item in
                    Button { seek(item.element.locator); player.play() } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(LibraryHit.clock(item.element.locator)).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 60, alignment: .leading)
                            Image(systemName: item.element.kind == .speech ? "waveform" : "eye").foregroundStyle(.secondary)
                            Text(item.element.text.isEmpty ? "Scene" : item.element.text).lineLimit(2)
                                .fontWeight(matching(item.element) ? .semibold : .regular)
                                .foregroundStyle(matching(item.element) ? Theme.accent : Color.primary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 140, maxHeight: video ? 200 : .infinity)
        }
        .padding(12)
        .onAppear {
            state.load(url, at: start, video: video)
            seek(start)
        }
    }
}

// MARK: - Pictures

private struct ImageMatch: View {
    let url: URL
    let words: [String]

    var body: some View {
        VStack(spacing: 10) {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(Library.shared.chunks(of: url.path).map(\.text).joined(separator: " "))
                .font(.callout).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
        }
        .padding(12)
    }
}

// MARK: - Text and code

private struct TextSurface: NSViewRepresentable {
    let url: URL
    let line: Int
    let words: [String]

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        let ext = url.pathExtension.lowercased()
        var text = ""
        // Documents such as Word files are shown from the index; plain text from the file itself.
        if ["rtf", "doc", "docx", "odt", "pptx", "xlsx", "zip", "tar", "gz", "tgz", "db", "sqlite", "sqlite3"].contains(ext) {
            text = Library.shared.chunks(of: url.path).map(\.text).joined(separator: "\n\n")
        } else if let handle = try? FileHandle(forReadingFrom: url) {
            let data = (try? handle.read(upToCount: 2_000_000)) ?? Data()
            try? handle.close()
            text = String(decoding: data, as: UTF8.self)
        }
        view.string = text
        let whole = text as NSString
        var marks = 0
        for word in words where !word.isEmpty {
            var search = NSRange(location: 0, length: whole.length)
            while marks < 2000 {
                let found = whole.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: search)
                if found.location == NSNotFound { break }
                view.textStorage?.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.4), range: found)
                marks += 1
                search = NSRange(location: NSMaxRange(found), length: whole.length - NSMaxRange(found))
            }
        }
        var start = 0
        var number = 1
        while number < line, start < whole.length {
            start = NSMaxRange(whole.lineRange(for: NSRange(location: start, length: 0)))
            number += 1
        }
        if line > 0, start < whole.length {
            let range = whole.lineRange(for: NSRange(location: start, length: 0))
            DispatchQueue.main.async {
                view.scrollRangeToVisible(range)
                view.showFindIndicator(for: range)
            }
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

private struct TextMatch: View {
    let url: URL
    let line: Int
    let words: [String]

    var body: some View {
        VStack(spacing: 0) {
            TextSurface(url: url, line: line, words: words)
            HStack {
                Text(line > 0 ? "Line \(line)" : "").foregroundStyle(.secondary)
                Spacer()
                Button("Open in VS Code") {
                    let path = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
                    if let link = URL(string: "vscode://file\(path):\(max(line, 1))") { NSWorkspace.shared.open(link) }
                }
                Button("Open in Xcode") {
                    _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xed"), arguments: ["--line", String(max(line, 1)), url.path])
                }
                Button("Open") { NSWorkspace.shared.open(url) }
            }
            .padding(8)
        }
    }
}
