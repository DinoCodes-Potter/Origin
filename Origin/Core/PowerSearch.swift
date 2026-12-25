import AppKit
import ApplicationServices
import AVFoundation
import PDFKit
import Speech
import Vision

// MARK: - Words that name a kind of file

enum Kinds {
    /// Saying any of these limits the results to that kind. Longer phrases are tried first.
    static let list: [(words: [String], exts: String)] = named + formats

    private static let named: [(words: [String], exts: String)] = [
        (["video", "videos", "vid", "vids", "movie", "movies", "clip", "clips", "footage", "screencast", "screencasts",
          "screen recording", "screen recordings", "video clip", "video clips", "music video", "music videos"],
         "mp4,mov,m4v,mkv,avi,webm"),
        (["image", "images", "photo", "photos", "picture", "pictures", "pic", "pics", "photograph", "photographs"],
         "png,jpg,jpeg,heic,gif,webp,tiff,bmp"),
        (["audio", "song", "songs", "music", "podcast", "podcasts", "recording", "recordings", "audio recording",
          "audio recordings", "voice recording", "voice memo", "voice memos", "voice note", "voice notes"],
         "mp3,m4a,wav,aac,aif,aiff,caf,flac,ogg,opus,m4b"),
        (["pdf", "pdfs"], "pdf"),
        (["document", "documents", "doc", "docs"], "pdf,doc,docx,rtf,txt,pages,odt,md"),
        (["word document", "word documents", "word doc", "word docs", "word file", "word files"], "doc,docx"),
        (["text file", "text files", "txt"], "txt,md"),
        (["spreadsheet", "spreadsheets", "excel", "excel sheet", "excel sheets", "csv"], "xlsx,xls,csv,tsv,numbers"),
        (["presentation", "presentations", "powerpoint", "powerpoints", "slide", "slides", "slide deck", "keynote"], "pptx,ppt,key"),
        (["zip", "zips", "archive", "archives", "zip file", "zip files"], "zip,tar,gz,tgz,rar,7z"),
        (["installer", "installers", "dmg", "dmgs", "disk image", "disk images"], "dmg,pkg"),
        (["notebook", "notebooks", "jupyter notebook"], "ipynb"),
    ]

    /// A format typed as a word limits the results to it. Words with an everyday meaning ("log", "swift", "key") are left out.
    private static let formats: [(words: [String], exts: String)] = ([
        ("rtf", "rtf,rtfd"), ("docx", "docx"), ("odt", "odt"), ("epub", "epub"), ("xlsx", "xlsx"), ("tsv", "tsv"), ("pptx", "pptx"),
        ("png", "png"), ("jpg", "jpg,jpeg"), ("jpeg", "jpg,jpeg"), ("heic", "heic"), ("gif", "gif"), ("webp", "webp"),
        ("svg", "svg"), ("tiff", "tif,tiff"), ("psd", "psd"),
        ("mp4", "mp4"), ("mov", "mov"), ("mkv", "mkv"), ("webm", "webm"), ("mp3", "mp3"), ("m4a", "m4a"), ("wav", "wav"),
        ("flac", "flac"), ("srt", "srt"),
        ("rar", "rar"), ("7z", "7z"), ("pkg", "pkg"), ("apk", "apk"), ("ipa", "ipa"), ("exe", "exe"), ("jar", "jar"),
        ("ipynb", "ipynb"), ("json", "json"), ("yaml", "yaml,yml"), ("yml", "yaml,yml"), ("toml", "toml"), ("xml", "xml"),
        ("html", "html,htm"), ("css", "css"), ("sql", "sql"), ("cpp", "cpp,cc,cxx"),
    ] as [(String, String)]).map { (words: [$0.0], exts: $0.1) }

    /// These are also everyday words ("swift response"), so they need "file", "script" or "code" after them.
    static let code: [(word: String, exts: String)] = [
        ("python", "py"), ("swift", "swift"), ("rust", "rs"), ("javascript", "js"), ("typescript", "ts,tsx"), ("java", "java"),
        ("html", "html,htm"), ("css", "css"), ("json", "json"), ("markdown", "md"), ("log", "log"), ("database", "sqlite,sqlite3,db"),
    ]

    /// Misspellings too short or too far off for the one-letter rule below.
    private static let slips = ["vedio": "video", "vedios": "videos", "vidio": "video", "vidios": "videos", "vdeo": "video",
                                "foto": "photo", "fotos": "photos", "musik": "music", "pfd": "pdf", "screenshoot": "screenshot",
                                "screenshoots": "screenshots"]

    /// Real words one letter away from a kind word, which must stay as typed.
    private static let real: Set<String> = ["audit", "audits", "moves", "movers", "sides", "slice", "slices", "slider", "chips",
                                            "photon", "photons", "excels", "expel", "sings", "installed", "archived", "imaged",
                                            "monuments", "pictured", "videoed", "moved", "frontage", "documented", "rewording"]

    private static let single: [String] = list.flatMap { $0.words }.filter { !$0.contains(" ") } + ["screenshot", "screenshots"]

    /// The word as it was meant: "vidoe" is "video", "documnet" is "document". Anything else comes back unchanged.
    static func spelled(_ word: String) -> String {
        if let fixed = slips[word] { return fixed }
        guard word.count >= 5, !single.contains(word), !real.contains(word) else { return word }
        let limit = word.count >= 9 ? 2 : 1
        return single.first { $0.first == word.first && $0.count >= 5 && distance(word, $0) <= limit } ?? word
    }

    /// Letters added, dropped, changed or swapped with a neighbour.
    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return max(x.count, y.count) }
        var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in 0...x.count { d[i][0] = i }
        for j in 0...y.count { d[0][j] = j }
        for i in 1...x.count {
            for j in 1...y.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[x.count][y.count]
    }

    /// Every phrase with its extensions, longest first. "video game" is a game, not a video.
    static let patterns: [(pattern: String, exts: String)] = {
        var phrases: [(phrase: String, exts: String)] = []
        for kind in list { for word in kind.words { phrases.append((word, kind.exts)) } }
        return phrases.sorted { $0.phrase.count > $1.phrase.count }.map { entry in
            let notGame = entry.phrase.hasPrefix("video") ? "(?! games?)" : ""
            return (pattern: entry.phrase + notGame + "(?: files?)?", exts: entry.exts)
        }
    }()
    static let codePatterns: [(pattern: String, exts: String)] = code.map { (pattern: $0.word + " (?:files?|scripts?|code)", exts: $0.exts) }
}

// MARK: - Plain English to filters

enum Plain {
    /// "rust files modified this week larger than 50KB containing tokio" → ext:rs modified:<7d size:>50kb "tokio"
    /// Filters applied as you type. A bare kind word ("python tutorial") stays a suggestion.
    static func applied(_ query: String) -> String? {
        // "report today.pdf" is a file name, not a request for today's files.
        guard query.range(of: "[^ ]\\.[A-Za-z][A-Za-z0-9]{1,4}( |$)", options: .regularExpression) == nil,
              let filter = translate(query),
              ["ext:", "is:screenshot", "on:", "modified:", "size:", "during:"].contains(where: { filter.contains($0) }) else { return nil }
        return filter
    }

    static func translate(_ query: String) -> String? {
        guard !query.hasPrefix("/"), !query.hasPrefix("~"), !query.contains(":"), !query.contains("\"") else { return nil }
        var text = " " + query.lowercased().split(separator: " ").map { Kinds.spelled(String($0)) }.joined(separator: " ") + " "
        var parts: [String] = []
        /// Removes the first match and returns its capture groups.
        func take(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "(?<= )(?:\(pattern))(?= )"),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let whole = Range(m.range, in: text) else { return nil }
            let groups = (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            text.replaceSubrange(whole, with: "")
            return groups
        }
        var content = ""
        if let g = take("(?:during|while (?:in|on|using)|in|on) (?:the |a |my )?(zoom|teams|facetime|webex|slack)(?: (?:call|meeting))?") {
            parts.append("during:" + g[1])
        }
        if let g = take("(?:containing|that contains?|mentioning|(?:where )?(?:someone )?mentions?|about|of an?) (.+?)(?= (?:from|modified|larger|bigger|smaller|this|last|today|yesterday) | $)") {
            content = g[1]
        }
        if take("screen ?shot(?:s|ted)?") != nil { parts.append("is:screenshot") }
        // Every kind named counts: "photos and videos" shows both.
        var exts: [String] = []
        for kind in Kinds.codePatterns + Kinds.patterns {
            var found = false
            while take(kind.pattern) != nil { found = true }
            if found { exts += kind.exts.split(separator: ",").map(String.init).filter { !exts.contains($0) } }
        }
        if !exts.isEmpty { parts.append("ext:" + exts.joined(separator: ",")) }
        // "12 july", "july 12th 2026", "in july". Without a year, the most recent one.
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let month = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
        let number = "(\\d{1,2})(?:st|nd|rd|th)?", year = "(?:,? (20\\d\\d))?"
        func date(_ name: String, _ day: String, _ written: String) {
            guard let index = months.firstIndex(of: String(name.prefix(3))) else { return }
            let m = index + 1, d = Int(day) ?? 0
            let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            let future = (m, d) > (now.month ?? 12, now.day ?? 31)
            let y = Int(written) ?? (now.year ?? 2026) - (future ? 1 : 0)
            // "31 june" or "45 july" is not a date, so keep it as words.
            let check = DateComponents(calendar: Calendar.current, year: y, month: m, day: max(d, 1))
            guard check.isValidDate, day.isEmpty || d > 0 else {
                parts += [day, name].filter { !$0.isEmpty }
                return
            }
            parts.append(d > 0 ? String(format: "on:%04d-%02d-%02d", y, m, d) : String(format: "on:%04d-%02d", y, m))
        }
        if let g = take("(?:from )?\(number) (?:of )?\(month)\(year)") { date(g[2], g[1], g[3]) }
        else if let g = take("(?:from )?\(month) \(number)\(year)") { date(g[1], g[2], g[3]) }
        else if let g = take("(?:in|from|during) \(month)\(year)") { date(g[1], "", g[2]) }
        for (word, op) in [("larger than|bigger than|over", ">"), ("smaller than|under", "<")] {
            if let g = take("(?:\(word)) (\\d+(?:\\.\\d+)?) ?(kb|mb|gb)") { parts.append("size:\(op)\(g[1])\(g[2])") }
        }
        while take("(?:modified|changed|edited|added|downloaded|taken|created|saved|made|recorded|took|shot|got)") != nil {}
        for (word, days) in [("(?:this|last|past) week", 7), ("(?:this|last|past) month", 30), ("(?:this|last|past) year", 365)] {
            if take("(?:from )?\(word)") != nil { parts.append("modified:<\(days)d") }
        }
        for (word, back) in [("today", 0), ("yesterday", 1)] where take("(?:from )?\(word)") != nil {
            let day = DateFormatter()
            day.dateFormat = "yyyy-MM-dd"
            parts.append("on:" + day.string(from: Date().addingTimeInterval(Double(-back) * 86_400)))
        }
        if let g = take("(?:from )?last (monday|tuesday|wednesday|thursday|friday|saturday|sunday)") {
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            let calendar = Calendar.current
            var back = (calendar.component(.weekday, from: Date()) - 1 - (names.firstIndex(of: g[1]) ?? 0) + 7) % 7
            if back == 0 { back = 7 }
            if let day = calendar.date(byAdding: .day, value: -back, to: Date()) {
                let c = calendar.dateComponents([.year, .month, .day], from: day)
                parts.append(String(format: "on:%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0))
            }
        }
        // Without a recognised filter this is an ordinary search.
        guard !parts.isEmpty else { return nil }
        let filler: Set<Substring> = ["files", "file", "find", "show", "me", "all", "my", "the", "a", "an", "that", "with", "from", "and",
                                      "only", "just", "please", "search", "get", "give", "want", "need", "looking", "or", "i", "we", "you", "did", "was", "were", "have", "had", "which", "those", "these", "some", "any", "of", "in", "on", "for"]
        // Words that describe the kind of file, which its contents are unlikely to spell out.
        var skip = filler
        if parts.contains("is:screenshot") { skip.formUnion(["diagram", "chart", "graph", "slide", "picture"]) }
        if parts.contains(where: { $0.hasPrefix("ext:") }) { skip.formUnion(["script", "code", "where", "tested", "test", "parameter", "parameters"]) }
        parts += text.split(separator: " ").filter { !skip.contains($0) }.map(String.init)
        if !content.isEmpty { parts.append("\"\(content)\"") }
        return parts.joined(separator: " ")
    }
}

// MARK: - Text inside awkward formats

enum Deep {
    static let formats: Set<String> = ["sqlite", "sqlite3", "db", "plist", "zip", "tar", "gz", "tgz", "json", "log"]

    /// Output of a system tool, capped so an archive bomb can't fill memory. Nothing is extracted to disk.
    static func run(_ tool: String, _ args: [String], limit: Int = 20_000_000) -> Data {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = args
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return Data() }
        var out = Data()
        while out.count < limit {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            out.append(chunk)
        }
        if task.isRunning { task.terminate() }
        return out
    }

    static func data(_ url: URL) -> Data? {
        let path = url.path
        switch url.pathExtension.lowercased() {
        case "sqlite", "sqlite3", "db": return run("/usr/bin/sqlite3", ["-readonly", path, ".dump"])
        case "plist":
            guard let raw = try? Data(contentsOf: url),
                  let object = try? PropertyListSerialization.propertyList(from: raw, format: nil) else { return nil }
            return Data("\(object)".utf8)
        case "zip": return run("/usr/bin/unzip", ["-Z1", path]) + run("/usr/bin/unzip", ["-p", "-P", "", path])
        case "tar", "gz", "tgz":
            let inside = run("/usr/bin/tar", ["-tf", path]) + run("/usr/bin/tar", ["-xOf", path])
            return inside.isEmpty ? run("/usr/bin/gzip", ["-dc", path]) : inside
        default: return nil
        }
    }

    static func recognise(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// A scanned PDF has no text of its own, so read its first pages as pictures.
    static func pdf(_ url: URL) -> Data? {
        guard let document = PDFDocument(url: url) else { return nil }
        if let text = document.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Data(text.utf8) }
        let pages = (0..<min(document.pageCount, 8)).map { index -> String in
            autoreleasepool {
                let picture = document.page(at: index)?.thumbnail(of: NSSize(width: 1600, height: 2000), for: .mediaBox)
                return picture?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(recognise) ?? ""
            }
        }
        return Data(pages.joined(separator: " ").utf8)
    }
}

// MARK: - Pictures, video and sound

enum Media {
    private static let images: Set<String> = ["png", "jpg", "jpeg", "heic"]
    private static let videos: Set<String> = ["mp4", "mov", "m4v"]
    private static let sounds = Extractor.sounds
    static var on: Bool { UserDefaults.standard.bool(forKey: "mediaSearch") }

    static func wanted(_ record: FileRecord) -> Bool {
        if record.source.kind == .screenshot { return true }
        return on && (images.contains(record.ext) || videos.contains(record.ext) || sounds.contains(record.ext))
    }

    /// Words that describe a file: text seen in it, things recognised in it, speech heard in it.
    static func describe(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        var frames: [CGImage] = []
        if images.contains(ext), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) {
            frames = [image]
        } else if videos.contains(ext) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1600, height: 1600)
            let length = CMTimeGetSeconds(blocking { try await asset.load(.duration) } ?? .zero)
            frames = (1...5).compactMap { try? generator.copyCGImage(at: CMTime(seconds: length * Double($0) / 6, preferredTimescale: 600), actualTime: nil) }
        }
        var words = frames.map { frame -> String in
            let classify = VNClassifyImageRequest()
            try? VNImageRequestHandler(cgImage: frame).perform([classify])
            let labels = (classify.results ?? []).filter { $0.confidence > 0.3 }.map(\.identifier)
            return Deep.recognise(frame) + " " + labels.joined(separator: " ")
        }
        if videos.contains(ext) || sounds.contains(ext) { words.append(speech(url)) }
        return words.joined(separator: " ")
    }

    /// On-device only: audio never leaves the Mac. Call off the main thread.
    private static func speech(_ url: URL) -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized, let recognizer = SFSpeechRecognizer(),
              recognizer.supportsOnDeviceRecognition,
              // Speech throws an exception, which Swift can't catch, on a video with no sound.
              blocking({ try await AVURLAsset(url: url).loadTracks(withMediaType: .audio) })?.isEmpty == false else { return "" }
        recognizer.queue = OperationQueue()
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let done = DispatchSemaphore(value: 0)
        var text = ""
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result { text = result.bestTranscription.formattedString }
            if error != nil || result?.isFinal == true { done.signal() }
        }
        if done.wait(timeout: .now() + 120) == .timedOut { task.cancel() }
        return text
    }
}

// MARK: - Menu items, System Settings and commit history

enum Jump {
    private static var app: NSRunningApplication?
    private static var menus: [(title: String, element: AXUIElement)] = []
    private static let lock = NSLock()

    /// The Menu search switch in Settings. On unless turned off.
    private static var menuSearch: Bool { UserDefaults.standard.object(forKey: "menuSearch") as? Bool ?? true }

    /// Call before Origin takes focus. Reads the front app's menus in the background.
    static func capture() {
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        app = front
        lock.lock(); menus = []; lock.unlock()
        guard menuSearch, AXIsProcessTrusted(), let pid = front?.processIdentifier else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [(String, AXUIElement)] = []
            func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
                var out: AnyObject?
                AXUIElementCopyAttributeValue(element, name as CFString, &out)
                return out
            }
            func walk(_ element: AXUIElement, _ path: [String], _ depth: Int) {
                guard depth < 8, found.count < 3000 else { return }
                let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
                let title = value(element, kAXTitleAttribute) as? String ?? ""
                let next = title.isEmpty ? path : path + [title]
                if children.isEmpty, !title.isEmpty { found.append((next.joined(separator: " › "), element)) }
                for child in children { walk(child, next, depth + 1) }
            }
            let target = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(target, 0.5)
            if let bar = value(target, kAXMenuBarAttribute) { walk(bar as! AXUIElement, [], 0) }
            lock.lock(); if app?.processIdentifier == pid { menus = found }; lock.unlock()
        }
    }

    /// A hand-picked list. macOS offers no way to enumerate its settings panes and their sections.
    private static let panes: [(String, String)] = {
        let security = "com.apple.preference.security?Privacy_"
        var list: [(String, String)] = [("Wi-Fi", "com.apple.wifi-settings-extension"), ("Bluetooth", "com.apple.BluetoothSettings"),
                ("Network", "com.apple.Network-Settings.extension"), ("Notifications", "com.apple.Notifications-Settings.extension"),
                ("Sound", "com.apple.Sound-Settings.extension"), ("Focus", "com.apple.Focus-Settings.extension"),
                ("General › About", "com.apple.SystemProfiler.AboutExtension"), ("General › Software Update", "com.apple.Software-Update-Settings.extension"),
                ("General › Storage", "com.apple.settings.Storage"), ("General › Login Items", "com.apple.LoginItems-Settings.extension"),
                ("Appearance", "com.apple.Appearance-Settings.extension"), ("Accessibility", "com.apple.Accessibility-Settings.extension"),
                ("Accessibility › Display", "com.apple.preference.universalaccess?Seeing_Display"),
                ("Desktop & Dock", "com.apple.Desktop-Settings.extension"), ("Displays", "com.apple.Displays-Settings.extension"),
                ("Wallpaper", "com.apple.Wallpaper-Settings.extension"), ("Battery", "com.apple.Battery-Settings.extension"),
                ("Lock Screen", "com.apple.Lock-Screen-Settings.extension"), ("Users & Groups", "com.apple.Users-Groups-Settings.extension"),
                ("Keyboard", "com.apple.Keyboard-Settings.extension"), ("Trackpad", "com.apple.Trackpad-Settings.extension"),
                ("Mouse", "com.apple.Mouse-Settings.extension"), ("Printers & Scanners", "com.apple.Print-Scan-Settings.extension")]
        list += ["Accessibility", "ScreenCapture", "AllFiles", "Camera", "Microphone", "Automation", "LocationServices", "SpeechRecognition"]
            .map { ("Privacy & Security › " + $0, security + $0) }
        return list
    }()

    static func items(_ q: String) -> [QuickItem] {
        let low = q.lowercased()
        guard low.count >= 3 else { return [] }
        if low.hasPrefix("commit ") {
            let words = String(q.dropFirst(7))
            return [QuickItem(id: "commits", title: "Search commits for “\(words)”", detail: "Opens the matches as a text file", symbol: "clock.arrow.circlepath") { commits(words) }]
        }
        let wanted = low.split(separator: " ")
        func matches(_ title: String) -> Bool { let t = title.lowercased(); return wanted.allSatisfy { t.contains($0) } }
        var out: [QuickItem] = []
        if menuSearch, low.hasPrefix("menu"), !AXIsProcessTrusted() {
            out.append(QuickItem(id: "ax", title: "Allow menu search", detail: "Turn on Origin under Accessibility, then reopen this bar", symbol: "lock.open") {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            })
        }
        lock.lock(); let found = menuSearch ? menus : []; lock.unlock()
        out += Tabs.items(wanted)
        out += found.enumerated().filter { matches($0.element.title) }.prefix(5).map { entry in
            QuickItem(id: "menu \(entry.offset)", title: entry.element.title, detail: "Menu in \(app?.localizedName ?? "app")", symbol: "filemenu.and.selection") {
                app?.activate(options: [])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { _ = AXUIElementPerformAction(entry.element.element, kAXPressAction as CFString) }
            }
        }
        out += panes.filter { matches($0.0) }.prefix(4).map { pane in
            QuickItem(id: "pane " + pane.0, title: pane.0, detail: "System Settings", symbol: "gearshape") {
                if let url = URL(string: "x-apple.systempreferences:" + pane.1) { NSWorkspace.shared.open(url) }
            }
        }
        return out
    }

    /// Looks for repositories up to three folders below home.
    private static func commits(_ words: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var report = ""
            func look(_ folder: String, _ depth: Int) {
                if fm.fileExists(atPath: folder + "/.git") {
                    let log = String(decoding: Deep.run("/usr/bin/git", ["-C", folder, "log", "--all", "-i", "-F", "--grep=" + words,
                                                                         "--date=short", "--format=%h  %ad  %s", "-n", "50"]), as: UTF8.self)
                    if !log.isEmpty { report += folder + "\n" + log + "\n" }
                } else if depth < 3 {
                    for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".") && name != "Library" {
                        look(folder + "/" + name, depth + 1)
                    }
                }
            }
            look(NSHomeDirectory(), 0)
            let file = fm.temporaryDirectory.appendingPathComponent("Origin commits.txt")
            try? (report.isEmpty ? "No commit messages match." : report).write(to: file, atomically: true, encoding: .utf8)
            DispatchQueue.main.async { _ = NSWorkspace.shared.open(file) }
        }
    }
}
