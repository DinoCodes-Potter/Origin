import CryptoKit
import Foundation

/// How often Origin asks GitHub whether there is a newer version. The value is in seconds.
enum UpdateFrequency: Int, CaseIterable, Identifiable {
    case hourly = 3600, twiceDaily = 43200, daily = 86400, weekly = 604800, never = 0
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .hourly: return "Every hour"
        case .twiceDaily: return "Twice a day"
        case .daily: return "Once a day"
        case .weekly: return "Once a week"
        case .never: return "Never"
        }
    }
}

struct Release: Equatable {
    let version: String
    let notes: String
    let page: URL
    let files: [String: URL]
}

/// The parts of updating that need no window: finding, downloading, checking and swapping.
enum Update {
    static let latest = URL(string: "https://api.github.com/repos/DinoCodes-Potter/Origin/releases?per_page=30")!

    struct Failure: Error { let message: String }

    static var imageName: String {
        #if arch(arm64)
        return "Origin-macOS-arm64.dmg"
        #else
        return "Origin-macOS-x86_64.dmg"
        #endif
    }

    static func parse(_ data: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        var files: [String: URL] = [:]
        for asset in object["assets"] as? [[String: Any]] ?? [] {
            if let name = asset["name"] as? String, let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
               url.scheme == "https" {
                files[name] = url
            }
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: object["body"] as? String ?? "", page: page, files: files)
    }

    static func isNewer(_ version: String, than current: String) -> Bool {
        version.compare(current, options: .numeric) == .orderedDescending
    }

    /// The newest release, with the notes of every version newer than `current`.
    static func newest(_ data: Data, since current: String) -> Release? {
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        let releases = rows.filter { $0["draft"] as? Bool != true && $0["prerelease"] as? Bool != true }
            .compactMap { (try? JSONSerialization.data(withJSONObject: $0)).flatMap(parse) }
            .sorted { isNewer($0.version, than: $1.version) }
        guard let top = releases.first else { return nil }
        let missed = releases.filter { isNewer($0.version, than: current) }
        let notes = missed.count < 2 ? plain(top.notes)
            : missed.map { "Version \($0.version)\n\(plain($0.notes))" }.joined(separator: "\n\n")
        return Release(version: top.version, notes: notes, page: top.page, files: top.files)
    }

    /// Release notes are written for a web page. This takes the markup out.
    static func plain(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: "\r", with: "")
        for (pattern, with) in [("(?m)^>\\s*\\[!\\w+\\]\\s*\n", ""), ("(?m)^>\\s?", ""), ("(?m)^#{1,6}\\s*", ""),
                                ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"), ("\\*\\*|`", ""), ("(?m)^[-*] ", "• ")] {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fetch(since current: String = "0") async throws -> Release {
        var request = URLRequest(url: latest)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = newest(data, since: current) else {
            throw Failure(message: "GitHub didn't answer. Try again later.")
        }
        return release
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The checksum listed for `name` must match. With a public key built in, the list must also be signed.
    static func verify(image: Data, name: String, sums: Data, signature: Data?, key: String?) throws {
        if let key, !key.isEmpty {
            guard let raw = Data(base64Encoded: key), let known = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
                  let signature, let text = String(data: signature, encoding: .utf8),
                  let bytes = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  known.isValidSignature(bytes, for: sums) else {
                throw Failure(message: "The update isn't signed by Origin's key, so it was thrown away.")
            }
        }
        let expected = String(decoding: sums, as: UTF8.self).split(separator: "\n")
            .map { $0.split(separator: " ") }.first { $0.count == 2 && $0[1] == name[...] }?.first
        guard let expected, expected.lowercased() == hash(image) else {
            throw Failure(message: "The download didn't match its checksum, so it was thrown away.")
        }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Takes the app out of a checked disk image and puts it where `app` is.
    static func install(image: URL, over app: URL, identifier: String, version: String) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("origin-update-" + UUID().uuidString)
        let mount = work.appendingPathComponent("image")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        guard run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path]) else {
            throw Failure(message: "Couldn't open the download.")
        }
        let copy = work.appendingPathComponent(app.lastPathComponent)
        let copied = run("/usr/bin/ditto", [mount.appendingPathComponent("Origin.app").path, copy.path])
        run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
        let info = NSDictionary(contentsOf: copy.appendingPathComponent("Contents/Info.plist"))
        guard copied, info?["CFBundleIdentifier"] as? String == identifier,
              info?["CFBundleShortVersionString"] as? String == version,
              run("/usr/bin/codesign", ["--verify", "--deep", copy.path]) else {
            throw Failure(message: "The download isn't a complete copy of Origin \(version).")
        }
        do { _ = try fm.replaceItemAt(app, withItemAt: copy) }
        catch { throw Failure(message: "Couldn't replace the app: \(error.localizedDescription)") }
    }
}
