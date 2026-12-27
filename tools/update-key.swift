// Signs updates so installed copies of Origin can tell they came from you.
//   swift tools/update-key.swift new                run once: writes the public key, prints the private one
//   swift tools/update-key.swift sign <file>        used by the build, key in UPDATE_SIGNING_KEY
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
if arguments.count == 2, arguments[1] == "new" {
    let key = Curve25519.Signing.PrivateKey()
    try (key.publicKey.rawRepresentation.base64EncodedString() + "\n")
        .write(toFile: ".github/update-key.pub", atomically: true, encoding: .utf8)
    print(key.rawRepresentation.base64EncodedString())
} else if arguments.count == 3, arguments[1] == "sign",
          let raw = ProcessInfo.processInfo.environment["UPDATE_SIGNING_KEY"]
              .flatMap({ Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    let signature = try key.signature(for: Data(contentsOf: URL(fileURLWithPath: arguments[2])))
    try signature.base64EncodedString().write(toFile: arguments[2] + ".sig", atomically: true, encoding: .utf8)
} else {
    print("usage: update-key.swift new | sign <file>")
    exit(1)
}
