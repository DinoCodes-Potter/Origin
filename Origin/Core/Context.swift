import AppKit
import ApplicationServices
import CoreAudio

/// A local log of which app and window were in front, so files can be found by what was going on.
final class Activity {
    static let shared = Activity()
    private struct Sample: Codable { let time: Date; let text: String; var doc: String? = nil }
    private var samples: [Sample] = []
    private let lock = NSLock()
    private var timer: Timer?
    private var unsaved = 0
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Origin/activity.json")

    func start() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Sample].self, from: data) { samples = saved }
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                              object: nil, queue: .main) { [weak self] _ in self?.record() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.record() }
        timer?.tolerance = 15
    }

    func forget() {
        lock.lock(); samples = []; lock.unlock()
        try? FileManager.default.removeItem(at: file)
    }

    private func record() {
        guard UserDefaults.standard.bool(forKey: "rememberActivity"),
              let app = NSWorkspace.shared.frontmostApplication else { return }
        var words = [app.localizedName ?? ""]
        var doc: String?
        if AXIsProcessTrusted() {
            let target = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(target, 0.2)
            var window: AnyObject?, title: AnyObject?, document: AnyObject?
            AXUIElementCopyAttributeValue(target, kAXFocusedWindowAttribute as CFString, &window)
            if let window { AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) }
            words.append(title as? String ?? "")
            // Editors and viewers say which file the window is showing.
            if let window { AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &document) }
            if let text = document as? String, let url = URL(string: text), url.isFileURL { doc = url.path }
        }
        // A call is often in the background while the screenshot is taken.
        let calls = ["us.zoom.xos": "zoom", "com.microsoft.teams2": "teams", "com.apple.FaceTime": "facetime", "Cisco-Systems.Spark": "webex"]
        // Only while the microphone is in use: Zoom left open all day is not a call.
        if Self.microphoneBusy {
            words.append("call")
            words += NSWorkspace.shared.runningApplications.compactMap { calls[$0.bundleIdentifier ?? ""] }
        }
        let text = words.joined(separator: " ").lowercased(), now = Date()
        lock.lock(); defer { lock.unlock() }
        if let last = samples.last, last.text == text, last.doc == doc, now.timeIntervalSince(last.time) < 240 { return }
        samples.append(Sample(time: now, text: text, doc: doc))
        samples.removeAll { now.timeIntervalSince($0.time) > 90 * 86_400 }
        if samples.count > 30_000 { samples.removeFirst(samples.count - 30_000) }
        unsaved += 1
        if unsaved >= 5, let data = try? JSONEncoder().encode(samples) {
            unsaved = 0
            try? data.write(to: file, options: .atomic)
        }
    }

    private static var microphoneBusy: Bool {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == 0 else { return false }
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == 0 && running != 0
    }

    /// What was on screen around a file's date, and whenever that file itself was open.
    func snapshot() -> (Date, String) -> String {
        lock.lock(); let all = samples; lock.unlock()
        var open: [String: String] = [:]
        for s in all { if let d = s.doc, (open[d]?.count ?? 0) < 2000 { open[d, default: ""] += " " + s.text } }
        return { date, path in
            var low = 0, high = all.count
            let from = date.addingTimeInterval(-600)
            while low < high { let mid = (low + high) / 2; if all[mid].time < from { low = mid + 1 } else { high = mid } }
            var text = open[path] ?? ""
            while low < all.count, all[low].time < date.addingTimeInterval(600) { text += " " + all[low].text; low += 1 }
            return text
        }
    }

    /// Moments when the app or window title contained `word`.
    func times(_ word: String) -> [Date] {
        lock.lock(); defer { lock.unlock() }
        return samples.filter { $0.text.contains(word) }.map(\.time)
    }
}

/// Tabs open right now in the running browsers, read when the quick search bar opens.
enum Tabs {
    private struct Tab { let app: String; let window: Int; let index: Int; let title: String }
    private static var open: [Tab] = []
    private static let lock = NSLock()
    private static let browsers = ["com.apple.Safari": "Safari", "com.google.Chrome": "Google Chrome",
                                   "com.brave.Browser": "Brave Browser", "com.microsoft.edgemac": "Microsoft Edge",
                                   "company.thebrowser.Browser": "Arc"]

    static func load() {
        let running = NSWorkspace.shared.runningApplications.compactMap { browsers[$0.bundleIdentifier ?? ""] }
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [Tab] = []
            for app in running {
                let title = app == "Safari" ? "name" : "title"
                let script = """
                set out to ""
                tell application "\(app)"
                repeat with w from 1 to count windows
                repeat with t from 1 to count tabs of window w
                set out to out & w & (character id 9) & t & (character id 9) & (\(title) of tab t of window w) & linefeed
                end repeat
                end repeat
                end tell
                return out
                """
                let output = String(decoding: Deep.run("/usr/bin/osascript", ["-e", script]), as: UTF8.self)
                for line in output.split(separator: "\n") {
                    let parts = line.split(separator: "\t", maxSplits: 2)
                    if parts.count == 3, let w = Int(parts[0]), let t = Int(parts[1]) {
                        found.append(Tab(app: app, window: w, index: t, title: String(parts[2])))
                    }
                }
            }
            lock.lock(); open = found; lock.unlock()
        }
    }

    static func items(_ wanted: [Substring]) -> [QuickItem] {
        lock.lock(); let all = open; lock.unlock()
        return all.filter { tab in let t = tab.title.lowercased(); return wanted.allSatisfy { t.contains($0) } }.prefix(5).map { tab in
            QuickItem(id: "tab \(tab.app) \(tab.window) \(tab.index)", title: tab.title, detail: "Open tab in \(tab.app)", symbol: "globe") {
                let select = tab.app == "Safari" ? "set current tab of window \(tab.window) to tab \(tab.index) of window \(tab.window)"
                    : "set active tab index of window \(tab.window) to \(tab.index)"
                let script = "tell application \"\(tab.app)\"\n\(select)\nset index of window \(tab.window) to 1\nactivate\nend tell"
                DispatchQueue.global().async { _ = Deep.run("/usr/bin/osascript", ["-e", script]) }
            }
        }
    }
}

/// Finds a file from a description of it: "the python script where I tested the 33M parameter model".
/// Clues add to a score, so one forgotten detail doesn't hide the file.
enum Recall {
    struct Clue { var exts: [String] = []; var shot = false; var call: String?; var terms: [String] = []; var filters = "" }

    private static let kinds = ["python": "py", "swift": "swift", "rust": "rs", "javascript": "js", "typescript": "ts,tsx",
        "notebook": "ipynb", "markdown": "md", "pdf": "pdf", "spreadsheet": "xlsx,csv,numbers", "presentation": "pptx,key",
        "video": "mp4,mov,m4v", "photo": "png,jpg,jpeg,heic", "image": "png,jpg,jpeg,heic"]
    private static let soft: Set<String> = ["diagram", "chart", "graph", "slide", "picture", "parameter", "parameters", "params"]
    private static let filler: Set<String> = Set(("the a an i we my me that this it where which when during while in on of with for to at from was is did had " +
        "call meeting zoom teams facetime webex screenshot screenshotted screenshots screen shot took taken file files script code tested test testing " +
        "wrote made saved worked working used find show one today yesterday last past week month year modified created downloaded " +
        "monday tuesday wednesday thursday friday saturday sunday").split(separator: " ").map(String.init))

    /// The word that starts a context search, set in Settings.
    static var keyword: String {
        let set = (UserDefaults.standard.string(forKey: "contextKeyword") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return set.isEmpty ? "recall" : set
    }

    static func parse(_ typed: String) -> Clue? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased() == keyword || trimmed.lowercased().hasPrefix(keyword + " ") else { return nil }
        let query = String(trimmed.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
        let low = query.lowercased()
        let words = low.split { !$0.isLetter && !$0.isNumber && $0 != "." }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return Clue() }
        var clue = Clue()
        clue.shot = words.contains { $0.hasPrefix("screenshot") } || low.contains("screen shot")
        let during = "(during|from|in|on) ((the|a|my|our|that|this) )?(zoom|teams|facetime|webex|call|meeting)"
        if clue.shot || low.range(of: during, options: .regularExpression) != nil {
            clue.call = ["zoom", "teams", "facetime", "webex"].first { words.contains($0) }
                ?? (words.contains("call") || words.contains("meeting") ? "call" : nil)
        }
        let meant = words.map(Kinds.spelled)
        for (word, exts) in kinds where meant.contains(word) || meant.contains(word + "s") { clue.exts += exts.split(separator: ",").map(String.init) }
        for kind in Kinds.list where kind.words.contains(where: meant.contains) {
            clue.exts += kind.exts.split(separator: ",").map(String.init).filter { !clue.exts.contains($0) }
        }
        let callWords: Set<String> = ["call", "meeting", "zoom", "teams", "facetime", "webex"]
        clue.terms = words.filter { word in (!filler.contains(word) || clue.call == nil && callWords.contains(word)) && kinds[word] == nil
            && !Kinds.list.contains { kind in kind.words.contains(Kinds.spelled(word)) } }
        // Dates and sizes are understood the same way as in plain-English filters.
        clue.filters = (Plain.translate(query) ?? "").split(separator: " ")
            .filter { $0.hasPrefix("on:") || $0.hasPrefix("modified:") || $0.hasPrefix("size:") }.joined(separator: " ")
        // A date already used as a filter is not also a word to look for.
        if clue.filters.contains("on:") {
            let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
            clue.terms.removeAll { term in
                months.contains { $0 == term || $0.prefix(3) == term } || Int(term.prefix(while: { $0.isNumber })).map { $0 <= 31 || (2000...2099).contains($0) } == true
            }
        }
        return clue
    }

    /// "33m" is usually written some other way inside code.
    private static func forms(_ term: String) -> [String] {
        let scale: [Character: (Int, String)] = ["k": (3, "thousand"), "m": (6, "million"), "b": (9, "billion")]
        guard let last = term.last, let unit = scale[last], let n = Int(term.dropLast()), n > 0, n < 10_000 else {
            return term.count > 4 && term.hasSuffix("s") && !term.hasSuffix("ss") ? [String(term.dropLast())] : [term]
        }
        let (power, name) = unit
        let zeros = String(repeating: "_000", count: power / 3)
        return [term, "\(n)\(zeros)", "\(n)" + zeros.replacingOccurrences(of: "_", with: ""),
                "\(n)" + zeros.replacingOccurrences(of: "_", with: ","), "\(n)e\(power)", "\(n) \(name)"]
    }

    /// Short words must stand alone: "ai" is not found in "said".
    private static func has(_ text: String, _ word: String) -> Bool {
        guard text.contains(word) else { return false }
        if word.count > 3 { return true }
        let alone = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: word) + "(?![a-z0-9])"
        return text.range(of: alone, options: .regularExpression) != nil
    }

    /// Off the main thread. `note` explains anything that couldn't be checked.
    static func find(_ clue: Clue, records: [FileRecord], texts: [String: String], alive: () -> Bool)
        -> (files: [FileRecord], why: [String: String], note: String?) {
        if clue.terms.isEmpty, clue.exts.isEmpty, clue.filters.isEmpty, !clue.shot, clue.call == nil {
            return ([], [:], "Describe the file, for example “\(keyword) the screenshot from my Zoom call”.")
        }
        let dates = Query.parse(clue.filters).keep
        let hidden = SourceIndex.excluded
        func allowed(_ r: FileRecord) -> Bool {
            (!clue.shot || r.source.kind == .screenshot) && (clue.exts.isEmpty || clue.exts.contains(r.ext))
                && !Ranking.isJunk(r.path) && !["/Library/", "/site-packages/", "/node_modules/", "/."].contains(where: { r.path.contains($0) })
                && !SourceIndex.isExcluded(r.path, hidden) && dates(r)
        }
        var pool: [String: FileRecord] = [:]
        for r in records where allowed(r) { pool[r.path] = r }
        if !clue.shot {
            var paths: [String] = []
            if clue.exts.isEmpty {
                for term in clue.terms { for form in forms(term) { paths += Spotlight.search([form]) } }
            } else {
                let names = clue.exts.map { "kMDItemFSName == \"*.\($0)\"c" }.joined(separator: " || ")
                let out = Deep.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), names])
                paths = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
            }
            for path in paths where pool[path] == nil {
                let r = Spotlight.record(path)
                if allowed(r) { pool[path] = r }
            }
        }
        var files = pool.values.sorted { $0.added > $1.added }
        var note: String?
        var inCall = false
        if let call = clue.call {
            let times = Activity.shared.times(call)
            let during = files.filter { f in times.contains { abs($0.timeIntervalSince(f.added)) < 300 } }
            if during.isEmpty {
                note = "No recorded \(call == "call" ? "" : call + " ")call matches, so the call was not used to narrow this."
            } else { files = during; inCall = true }
        }
        if clue.call != nil, !UserDefaults.standard.bool(forKey: "rememberActivity") {
            note = "Turn on “Remember what I was doing” in Settings so Origin can use calls and open windows."
        }
        let around = Activity.shared.snapshot()
        let needed = clue.terms.filter { !soft.contains($0) }
        var scored: [(file: FileRecord, points: [String: Int])] = []
        var count: [String: Int] = [:]
        var looked = 0
        var why: [String: String] = [:]
        for (index, file) in files.prefix(4000).enumerated() {
            if !alive() { break }
            looked += 1
            autoreleasepool {
                var body = texts[file.path]?.lowercased() ?? ""
                // Only the newest files are opened, and only small ones.
                if body.isEmpty, index < 1500, file.size < 1_000_000, !clue.shot,
                   !["png", "jpg", "jpeg", "heic", "mp4", "mov", "m4v", "zip", "dmg"].contains(file.ext),
                   let data = TextReader.data(file.url) {
                    body = String(decoding: data.prefix(500_000), as: UTF8.self).lowercased()
                }
                let name = file.name.lowercased(), seen = around(file.added, file.path)
                var matched: [String: Int] = [:], strong = false, reasons: [String] = []
                for term in clue.terms {
                    let all = forms(term), weight = all.count > 1 ? 3 : 1
                    var points = 0
                    if all.contains(where: { has(name, $0) }) { points += 6; reasons.append("\(term) in name") }
                    if all.contains(where: { has(body, $0) }) { points += 4; reasons.append("\(term) inside") }
                    if all.contains(where: { has(seen, $0) }) { points += 3; reasons.append("\(term) on screen then") }
                    if points > 0 {
                        matched[term] = points * weight
                        count[term, default: 0] += 1
                        if !soft.contains(term) { strong = true }
                    }
                }
                if inCall { reasons.insert("taken during the call", at: 0) }
                if strong || inCall || needed.isEmpty {
                    scored.append((file: file, points: matched))
                    why[file.path] = reasons.prefix(3).joined(separator: " · ")
                }
            }
        }
        // A word found in few files says far more than one found in most of them.
        var ranked: [(file: FileRecord, score: Double)] = []
        for entry in scored {
            var score = 0.0
            for (term, points) in entry.points {
                score += Double(points) * (0.2 + log(Double(looked + 1) / Double((count[term] ?? 0) + 1)))
            }
            ranked.append((file: entry.file, score: score))
        }
        ranked.sort { $0.score != $1.score ? $0.score > $1.score : $0.file.added > $1.file.added }
        // Drop matches far weaker than the best one, unless the call already narrowed the list.
        let floor = inCall ? 0 : (ranked.first?.score ?? 0) * 0.35
        let found = ranked.filter { $0.score >= floor }.prefix(50).map { $0.file }
        var understood: [String] = []
        if clue.shot { understood.append("screenshots") }
        if !clue.exts.isEmpty { understood.append(clue.exts.joined(separator: ", ") + " files") }
        if inCall { understood.append("during a call") }
        if !clue.filters.isEmpty { understood.append(clue.filters) }
        if !clue.terms.isEmpty { understood.append("words: " + clue.terms.joined(separator: ", ")) }
        var lines = ["Looking for " + understood.joined(separator: " · ")]
        if found.isEmpty { lines.append("Nothing matched. Try fewer or different words.") }
        if let note { lines.append(note) }
        return (found, why, lines.joined(separator: "\n"))
    }
}
