import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Files locked away: encrypted with AES-256, opened only after Touch ID or the Mac password.
enum Vault {
    struct Item: Codable, Identifiable {
        let id: String      // name of the encrypted blob
        let name: String
        let original: String
        let size: Int64
        let locked: Date
        /// The file's "where from" record, tags and download warning, encrypted like the file.
        var notes: Data? = nil
    }

    private static let kept = ["com.apple.metadata:kMDItemWhereFroms", "com.apple.metadata:_kMDItemUserTags",
                               "com.apple.FinderInfo", "com.apple.quarantine"]

    private static func notes(of url: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        for name in kept {
            let size = getxattr(url.path, name, nil, 0, 0, 0)
            guard size > 0 else { continue }
            var data = Data(count: size)
            if data.withUnsafeMutableBytes({ getxattr(url.path, name, $0.baseAddress, size, 0, 0) }) == size { out[name] = data }
        }
        return out
    }

    static var folder: URL { Library.folder.appendingPathComponent("Vault") }

    enum Failure: LocalizedError {
        case key, damaged, verify, notAFile, changed
        var errorDescription: String? {
            switch self {
            case .key: return "The vault key could not be read from your keychain."
            case .damaged: return "The locked copy is damaged or the key is wrong."
            case .verify: return "The encrypted copy did not match, so the original was left in place."
            case .changed: return "The file changed while it was being locked, so it was left in place. Try again."
            case .notAFile: return "Only single files can be locked. Compress a folder first."
            }
        }
    }

    private static let chunk = 4 << 20
    private static let service = "Origin Vault"

    static func authenticate(_ reason: String, _ done: @escaping (Bool) -> Void) {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }

    // MARK: Key

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "key"]
    }

    private static func stored() -> (OSStatus, Data?) {
        var request = query()
        request[kSecReturnData as String] = true
        var out: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &out)
        return (status, out as? Data)
    }

    /// A new key is made only when the keychain says there is none. Any other error must not
    /// replace it, or everything already locked would be lost.
    private static func key() throws -> SymmetricKey {
        let (status, data) = stored()
        if status == errSecSuccess, let data, data.count == 32 { return SymmetricKey(data: data) }
        guard status == errSecItemNotFound, try readItems().isEmpty else { throw Failure.key }
        let made = SymmetricKey(size: .bits256)
        try store(made.withUnsafeBytes { Data($0) })
        return made
    }

    private static func store(_ data: Data) throws {
        var add = query()
        add[kSecValueData as String] = data
        SecItemDelete(query() as CFDictionary)
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw Failure.key }
    }

    /// Shown to the person to write down. Without it, a lost keychain means lost files.
    static func recoveryKey() -> String? {
        (try? key())?.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    /// Restores access on a new Mac. Refused unless it really opens what is in the vault.
    static func restore(_ text: String) -> Bool {
        guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else { return false }
        if let first = items().first {
            do {
                try decrypt(blob(first.id), key: SymmetricKey(data: data)) { _ in }
            } catch { return false }
        }
        return (try? store(data)) != nil
    }

    // MARK: List

    private static var indexFile: URL { folder.appendingPathComponent("index.json") }
    private static func blob(_ id: String) -> URL { folder.appendingPathComponent(id + ".originvault") }

    static func items() -> [Item] { (try? readItems()) ?? [] }

    /// Empty only when there is no list yet. A damaged or unreadable one throws, so that nothing
    /// writes over it and loses track of the files already locked.
    private static func readItems() throws -> [Item] {
        guard FileManager.default.fileExists(atPath: indexFile.path) else { return [] }
        return try JSONDecoder().decode([Item].self, from: Data(contentsOf: indexFile))
    }

    private static func save(_ items: [Item]) throws {
        try JSONEncoder().encode(items).write(to: indexFile, options: .atomic)
    }

    // MARK: Encryption

    /// Each block is sealed with its position and whether it is the last, so none can be
    /// dropped or reordered without being noticed.
    private static func label(_ index: Int, last: Bool) -> Data { Data("\(index):\(last ? 1 : 0)".utf8) }

    private static func encrypt(_ source: URL, to target: URL, key: SymmetricKey) throws -> SHA256Digest {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var hash = SHA256()
        var current = try input.read(upToCount: chunk) ?? Data()
        var index = 0
        while true {
            let following = try autoreleasepool { try input.read(upToCount: chunk) ?? Data() }
            let last = following.isEmpty
            hash.update(data: current)
            let box = try AES.GCM.seal(current, using: key, authenticating: label(index, last: last))
            guard let sealed = box.combined else { throw Failure.verify }
            var length = UInt32(sealed.count).bigEndian
            try output.write(contentsOf: Data(bytes: &length, count: 4))
            try output.write(contentsOf: sealed)
            if last { break }
            current = following
            index += 1
        }
        try output.synchronize()
        return hash.finalize()
    }

    private static func decrypt(_ source: URL, key: SymmetricKey, _ sink: (Data) throws -> Void) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        func block() throws -> Data? {
            guard let header = try input.read(upToCount: 4), header.count == 4 else { return nil }
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= chunk + 64, let body = try input.read(upToCount: length), body.count == length else {
                throw Failure.damaged
            }
            return body
        }
        guard var current = try block() else { throw Failure.damaged }
        var index = 0
        while true {
            let following = try block()
            let box = try AES.GCM.SealedBox(combined: current)
            let plain = try AES.GCM.open(box, using: key, authenticating: label(index, last: following == nil))
            try sink(plain)
            guard let following else { return }
            current = following
            index += 1
        }
    }

    // MARK: Lock and unlock

    /// The original is removed only after the encrypted copy has been read back and compared.
    static func lock(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw Failure.notAFile }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let key = try key()
        let id = UUID().uuidString
        let target = blob(id)
        let marks = notes(of: url)
        let sealedMarks = marks.isEmpty ? nil : try AES.GCM.seal(PropertyListEncoder().encode(marks), using: key).combined
        func changed() throws -> Date? { try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date }
        let written = try changed()
        do {
            let before = try encrypt(url, to: target, key: key)
            var check = SHA256()
            try decrypt(target, key: key) { check.update(data: $0) }
            guard check.finalize() == before else { throw Failure.verify }
            // Something wrote to the file while it was being copied: keep the original.
            guard try changed() == written else { throw Failure.changed }
            var all = try readItems()
            all.append(Item(id: id, name: url.lastPathComponent, original: url.path,
                            size: Int64(values.fileSize ?? 0), locked: Date(), notes: sealedMarks))
            try save(all)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        try FileManager.default.removeItem(at: url)
        Library.shared.purge([url.path])
    }

    /// A free name in the folder; nothing is ever replaced.
    static func free(_ wanted: URL) -> URL {
        var url = wanted
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let stem = wanted.deletingPathExtension().lastPathComponent
            var name = "\(stem) \(n)"
            if !wanted.pathExtension.isEmpty { name += "." + wanted.pathExtension }
            url = wanted.deletingLastPathComponent().appendingPathComponent(name)
            n += 1
        }
        return url
    }

    /// Puts the file back where it was, or in Downloads if that folder is gone.
    static func unlock(_ item: Item) throws -> URL {
        let key = try key()
        var home = URL(fileURLWithPath: item.original)
        if !FileManager.default.fileExists(atPath: home.deletingLastPathComponent().path) {
            home = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent(item.name)
        }
        let target = free(home)
        let part = target.appendingPathExtension("unlocking")
        do {
            FileManager.default.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: part)
            defer { try? output.close() }
            try decrypt(blob(item.id), key: key) { try output.write(contentsOf: $0) }
            try output.synchronize()
            try FileManager.default.moveItem(at: part, to: target)
            if let sealed = item.notes, let box = try? AES.GCM.SealedBox(combined: sealed),
               let plain = try? AES.GCM.open(box, using: key),
               let marks = try? PropertyListDecoder().decode([String: Data].self, from: plain) {
                for (name, data) in marks {
                    _ = data.withUnsafeBytes { setxattr(target.path, name, $0.baseAddress, data.count, 0, 0) }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        try save(readItems().filter { $0.id != item.id })
        try? FileManager.default.removeItem(at: blob(item.id))
        return target
    }
}
