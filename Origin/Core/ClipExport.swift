import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Saves part of a video as a new file, or as a timeline for an editor. The original is never changed.
enum ClipExport {
    private static func ask(_ name: String, _ ext: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + "." + ext
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    /// Copies the streams without re-encoding, so it is fast and loses no quality.
    /// The cut lands on the nearest keyframe.
    static func save(_ url: URL, from start: Double, to end: Double) {
        let ext = url.pathExtension.lowercased() == "mp4" ? "mp4" : "mov"
        let stem = url.deletingPathExtension().lastPathComponent + " clip"
        guard let target = ask(stem, ext) else { return }
        guard target.standardizedFileURL != url.standardizedFileURL else {
            tell("Choose another name", "A clip can't replace the video it is cut from.")
            return
        }
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetPassthrough) else {
            tell("This video can't be trimmed", url.lastPathComponent)
            return
        }
        // The save panel already asked about replacing.
        try? FileManager.default.removeItem(at: target)
        session.outputURL = target
        session.outputFileType = ext == "mp4" ? .mp4 : .mov
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                        end: CMTime(seconds: end, preferredTimescale: 600))
        session.exportAsynchronously {
            DispatchQueue.main.async {
                if session.status == .completed { NSWorkspace.shared.activateFileViewerSelecting([target]) }
                else { tell("The clip wasn't saved", session.error?.localizedDescription ?? "Unknown error") }
            }
        }
    }

    // MARK: Timelines

    private struct Info {
        let timebase: Int
        let ntsc: Bool
        let width: Int
        let height: Int
        let duration: Double
        let audio: Bool

        var fps: Double { ntsc ? Double(timebase) * 1000 / 1001 : Double(timebase) }
        func frames(_ seconds: Double) -> Int { Int((seconds * fps).rounded()) }
        /// FCPXML wants exact fractions of a second.
        func time(_ frames: Int) -> String {
            ntsc ? "\(frames * 1001)/\(timebase * 1000)s" : "\(frames)/\(timebase)s"
        }
    }

    private static func info(_ url: URL) async -> Info? {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let (nominal, natural, transform) = try await track.load(.nominalFrameRate, .naturalSize, .preferredTransform)
            let rate = Double(nominal)
            guard rate > 0 else { return nil }
            let timebase = Int(rate.rounded())
            let ntsc = abs(rate - Double(timebase) * 1000 / 1001) < 0.01
            let size = natural.applying(transform)
            let duration = try await asset.load(.duration)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            return Info(timebase: timebase, ntsc: ntsc, width: Int(abs(size.width)), height: Int(abs(size.height)),
                        duration: CMTimeGetSeconds(duration), audio: !audio.isEmpty)
        } catch { return nil }
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func write(_ xml: String, to target: URL) {
        do {
            try xml.write(to: target, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { tell("The timeline wasn't saved", error.localizedDescription) }
    }

    /// Final Cut Pro and DaVinci Resolve.
    static func fcpxml(_ url: URL, from start: Double, to end: Double) {
        Task { @MainActor in
            guard let i = await info(url) else { tell("No video track", url.lastPathComponent); return }
            saveFCPXML(url, i, from: start, to: end)
        }
    }

    private static func saveFCPXML(_ url: URL, _ i: Info, from start: Double, to end: Double) {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let target = ask(stem + " clip", "fcpxml") else { return }
        let name = escape(stem), source = escape(url.absoluteString)
        let first = i.frames(start), length = max(1, i.frames(end) - i.frames(start))
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.9">
          <resources>
            <format id="r1" frameDuration="\(i.time(1))" width="\(i.width)" height="\(i.height)"/>
            <asset id="r2" name="\(name)" start="0s" duration="\(i.time(i.frames(i.duration)))" hasVideo="1" hasAudio="\(i.audio ? 1 : 0)" format="r1">
              <media-rep kind="original-media" src="\(source)"/>
            </asset>
          </resources>
          <library>
            <event name="Origin">
              <project name="\(name) clip">
                <sequence format="r1" duration="\(i.time(length))" tcStart="0s">
                  <spine>
                    <asset-clip ref="r2" name="\(name)" offset="0s" start="\(i.time(first))" duration="\(i.time(length))"/>
                  </spine>
                </sequence>
              </project>
            </event>
          </library>
        </fcpxml>
        """
        write(xml, to: target)
    }

    /// Premiere Pro (Final Cut 7 XML, which Premiere imports).
    static func premiere(_ url: URL, from start: Double, to end: Double) {
        Task { @MainActor in
            guard let i = await info(url) else { tell("No video track", url.lastPathComponent); return }
            savePremiere(url, i, from: start, to: end)
        }
    }

    private static func savePremiere(_ url: URL, _ i: Info, from start: Double, to end: Double) {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let target = ask(stem + " clip", "xml") else { return }
        let name = escape(url.lastPathComponent)
        let first = i.frames(start), last = max(i.frames(end), i.frames(start) + 1)
        let length = last - first, whole = i.frames(i.duration)
        let rate = "<rate><timebase>\(i.timebase)</timebase><ntsc>\(i.ntsc ? "TRUE" : "FALSE")</ntsc></rate>"
        let file = """
        <file id="f1"><name>\(name)</name><pathurl>\(escape(url.absoluteString))</pathurl>\(rate)<duration>\(whole)</duration>
        <media><video/>\(i.audio ? "<audio/>" : "")</media></file>
        """
        func clip(_ id: String, _ body: String) -> String {
            "<clipitem id=\"\(id)\"><name>\(name)</name><duration>\(whole)</duration>\(rate)"
                + "<start>0</start><end>\(length)</end><in>\(first)</in><out>\(last)</out>\(body)</clipitem>"
        }
        let audio = i.audio ? "<audio><track>\(clip("a1", "<file id=\"f1\"/>"))</track></audio>" : ""
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE xmeml>
        <xmeml version="5">
          <sequence>
            <name>\(escape(stem)) clip</name><duration>\(length)</duration>\(rate)
            <media><video><track>\(clip("v1", file))</track></video>\(audio)</media>
          </sequence>
        </xmeml>
        """
        write(xml, to: target)
    }
}
