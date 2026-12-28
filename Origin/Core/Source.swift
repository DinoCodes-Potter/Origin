import Foundation

/// The name people call a website by: "chase.com" is "chase".
func siteName(_ site: String) -> String? {
    let parts = site.lowercased().split(separator: ".").map(String.init)
    guard parts.count > 1, !site.contains(" ") else { return nil }
    var i = parts.count - 2
    if i > 0, ["co", "com", "org", "net", "ac", "gov"].contains(parts[i]) { i -= 1 }
    return parts[i].count > 2 ? parts[i] : nil
}

/// Where a file came from, worked out from the `kMDItemWhereFroms` list macOS stores on downloads.
/// Browsers store `[downloadURL, pageURL]`; Mail stores a `message:` id plus the sender.
struct Source: Hashable, Codable {
    enum Kind: String, Codable {
        case web, mail, screenshot, local, other
    }

    let kind: Kind
    /// The address the bytes were fetched from (may be a CDN).
    let downloadURL: URL?
    /// The page the person was on when they clicked download.
    let pageURL: URL?
    /// What we group and label by: "github.com", "ana@example.com", "Other".
    let site: String
    /// Everything searchable about the origin, lowercased.
    let searchText: String

    /// The most useful address to open in a browser.
    var openableURL: URL? {
        if let pageURL { return pageURL }
        return downloadURL
    }

    // MARK: Parsing

    static func parse(_ froms: [String]) -> Source? {
        let items = froms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !items.isEmpty else { return nil }

        if items.contains(where: { $0.lowercased().hasPrefix("message:") }) {
            let others = items.filter { !$0.lowercased().hasPrefix("message:") }
            let sender = others.compactMap(email(in:)).first
            let site = sender ?? "Mail"
            return Source(kind: .mail, downloadURL: nil, pageURL: nil, site: site,
                          searchText: "mail email attachment \(others.joined(separator: " "))".lowercased())
        }

        let urls = items.compactMap { webURL($0) }
        guard let download = urls.first else {
            return Source(kind: .other, downloadURL: nil, pageURL: nil, site: "Other",
                          searchText: items.joined(separator: " ").lowercased())
        }
        // A referrer that is a different address is the "page"; otherwise the download address is all we know.
        let page = urls.dropFirst().first(where: { $0 != download })

        // The page is a better label than a CDN host like objects.githubusercontent.com.
        let labelHost = page?.host ?? download.host ?? ""
        let site = registrableDomain(labelHost)
        let text = ([download.absoluteString, page?.absoluteString ?? "", site]).joined(separator: " ").lowercased()
        return Source(kind: .web, downloadURL: download, pageURL: page, site: site, searchText: text)
    }

    private static func webURL(_ string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              ["http", "https", "ftp"].contains(scheme), let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// "Ana Ruiz <ana@example.com>" -> "ana@example.com"; plain addresses pass through.
    static func email(in text: String) -> String? {
        var candidate = text
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            candidate = String(text[text.index(after: open)..<close])
        }
        candidate = candidate.trimmingCharacters(in: .whitespaces).lowercased()
        let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !candidate.contains(" ") else { return nil }
        return candidate
    }

    // MARK: Domains

    private static let twoPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "co.nz", "org.nz", "govt.nz",
        "co.in", "net.in", "org.in", "ac.in", "gov.in", "nic.in", "edu.in",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "co.kr", "or.kr", "go.kr",
        "co.za", "org.za", "gov.za",
        "com.br", "org.br", "gov.br", "net.br",
        "com.mx", "com.ar", "com.co", "com.pe",
        "com.cn", "org.cn", "gov.cn", "edu.cn",
        "com.hk", "com.sg", "com.tw", "com.my", "com.ph", "com.vn",
        "com.tr", "com.ua", "com.pl", "co.il", "co.id", "co.th",
    ]

    /// "www.docs.example.co.uk" -> "example.co.uk". IP addresses and bare hosts pass through.
    static func registrableDomain(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasSuffix(".") { h.removeLast() }
        let labels = h.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return h }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if twoPartSuffixes.contains(lastTwo) {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }
}
