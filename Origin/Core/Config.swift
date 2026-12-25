import Foundation

enum Config {
    static let appName = "Origin"

    /// Base64 of the raw Ed25519 public key printed by `tools/keygen.py`.
    /// While this is empty the app runs as a development build: no trial, no paywall.
    static let publicKeyBase64 = ""

    /// Where the "Buy" button sends people. Replace with your checkout link.
    static let purchaseURL = URL(string: "https://example.com/origin")!

    static let trialDays = 14
}
