import Combine
import CryptoKit
import Foundation

/// Offline licensing: a key is `base64url(email).base64url(ed25519 signature of the email)`.
/// Keys are issued with `tools/make_license.py`; the app only holds the public half.
final class LicenseManager: ObservableObject {
    enum State: Equatable {
        case development
        case unlocked(email: String)
        case trial(daysLeft: Int)
        case expired

        var isExpired: Bool { self == .expired }
    }

    @Published private(set) var state: State = .development

    private let keyDefaultsKey = "licenseKey"
    private let installDefaultsKey = "installDate"

    init() {
        refresh()
    }

    func refresh() {
        let new = current()
        if state != new { state = new }
    }

    private func current() -> State {
        guard !Config.publicKeyBase64.isEmpty else {
            return .development
        }
        if let key = UserDefaults.standard.string(forKey: keyDefaultsKey), let email = Self.verify(key) {
            return .unlocked(email: email)
        }
        let elapsed = Calendar.current.dateComponents([.day], from: installDate(), to: Date()).day ?? 0
        let left = Config.trialDays - max(elapsed, 0)
        return left > 0 ? .trial(daysLeft: left) : .expired
    }

    /// Returns an error message, or nil on success.
    func activate(_ rawKey: String) -> String? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "Paste your license key first." }
        guard Self.verify(key) != nil else { return "That key isn't valid. Check for a missing character." }
        UserDefaults.standard.set(key, forKey: keyDefaultsKey)
        refresh()
        return nil
    }

    func deactivate() {
        UserDefaults.standard.removeObject(forKey: keyDefaultsKey)
        refresh()
    }

    // MARK: Trial start (kept in two places so a casual defaults reset doesn't restart it)

    private func installDate() -> Date {
        let defaults = UserDefaults.standard
        let fileURL = Self.markerURL()
        let fromDefaults = defaults.object(forKey: installDefaultsKey) as? Date
        var fromFile: Date?
        if let text = try? String(contentsOf: fileURL, encoding: .utf8), let seconds = Double(text) {
            fromFile = Date(timeIntervalSince1970: seconds)
        }

        let start = [fromDefaults, fromFile].compactMap { $0 }.min() ?? Date()
        if fromDefaults != start { defaults.set(start, forKey: installDefaultsKey) }
        if fromFile != start {
            try? String(start.timeIntervalSince1970).write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return start
    }

    private static func markerURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Origin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(".install")
    }

    // MARK: Verification

    /// Returns the licensed email if the key is genuine.
    static func verify(_ key: String) -> String? {
        guard let publicData = Data(base64Encoded: Config.publicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicData)
        else { return nil }

        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let emailData = Data(base64URL: String(parts[0])),
              let signature = Data(base64URL: String(parts[1])),
              let email = String(data: emailData, encoding: .utf8)
        else { return nil }

        return publicKey.isValidSignature(signature, for: emailData) ? email : nil
    }
}

private extension Data {
    init?(base64URL string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        self.init(base64Encoded: s)
    }
}
