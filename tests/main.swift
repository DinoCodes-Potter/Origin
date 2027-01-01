import CryptoKit
import Foundation

var failed = 0
func check(_ what: String, _ ok: Bool) {
    print(ok ? "PASS" : "FAIL", what)
    if !ok { failed += 1 }
}
func wait(_ seconds: Double, until done: () -> Bool) {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
}

// Only this Mac, and nothing that would be passed on to a cloud.
check("local address accepted", LocalAI.url("/v1/models", on: "localhost:1234/v1")?.absoluteString == "http://localhost:1234/v1/models")
check("outside address refused", LocalAI.url("", on: "http://example.com") == nil && LocalAI.url("", on: "http://192.168.1.4:11434") == nil)
check("cloud model hidden", LocalAI.isRemote("gpt-oss:120b-cloud") && !LocalAI.isRemote("qwen2.5:0.5b"))
check("thinking removed", LocalAI.withoutThinking("<think>hm</think>\nYes.") == "Yes.")

var models: [String]?
var listed = false
Task { models = await LocalAI.models(); listed = true }
wait(30) { listed }
let names = models ?? []
let embedder = names.first { $0.hasPrefix("all-minilm") } ?? ""
let llm = names.first { $0.hasPrefix("qwen2.5") } ?? ""
check("lists the server's models \(names)", !embedder.isEmpty && !llm.isEmpty)

// Indexed before switching, so the switch has to redo it from stored text.
let documents = [
    "/tmp/a.txt": "The landlord agreed that the monthly rent for the flat is 900 pounds, due on the first.",
    "/tmp/b.txt": "Whisk the eggs with sugar, fold in the flour and bake the sponge cake for thirty minutes.",
    "/tmp/c.txt": "The telescope showed the rings of Saturn and four moons of Jupiter last night.",
]
for (path, text) in documents {
    try! text.write(toFile: path, atomically: true, encoding: .utf8)  // Only files that exist are quoted.
    Library.shared.replace(path: path, stamp: "1", chunks: [Chunk(kind: .text, locator: 0, text: text)])
}
UserDefaults.standard.set(llm, forKey: "localLLM")
Embedder.shared.useOwn(embedder)
check("own embedder in use", Embedder.active == .custom && Embedder.ready && !Embedder.usesApple)
RunLoop.main.run(until: Date().addingTimeInterval(10))

var hits: [Passage] = []
var searched = false
DispatchQueue.global().async { hits = Library.shared.passages("tenant housing cost", limit: 2); searched = true }
wait(60) { searched }
check("meaning search finds the rent file \(hits.map { $0.path })", hits.first?.path == "/tmp/a.txt")

Assistant.shared.question = "How much is the monthly rent?"
Assistant.shared.ask()
wait(5) { Assistant.shared.working != nil }
wait(240) { Assistant.shared.working == nil }
print("ANSWER:", Assistant.shared.answer, Assistant.shared.problem ?? "")
check("own LLM answers from the files", Assistant.shared.answer.contains("900"))

var reply: String?
var replied = false
Task { reply = await Ask.reply("Reply with the single word: hello"); replied = true }
wait(120) { replied }
check("description search uses own LLM", reply?.lowercased().contains("hello") == true)
Embedder.shared.useOwn("")
check("switching back", Embedder.active != .custom)

// Small models and long pieces, and a server that is off.
Embedder.shared.useOwn(embedder)
var long: [[Int8]]?
var embedded = false
DispatchQueue.global().async { long = Embedder.shared.vectors([String(repeating: "harbour lantern ", count: 300)], model: .custom); embedded = true }
wait(60) { embedded }
check("long piece embedded by a small model", long?.count == 1)
Embedder.shared.useOwn("")

// The vault hands back what it was given.
let secret = URL(fileURLWithPath: NSHomeDirectory() + "/origin-vault-test-\(UUID().uuidString).txt")
try! "secret".write(to: secret, atomically: true, encoding: .utf8)
let mark = Data("where it came from".utf8)
_ = mark.withUnsafeBytes { setxattr(secret.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, mark.count, 0, 0) }
do {
    try Vault.lock(secret)
    let item = Vault.items().first { $0.original == secret.path }!
    check("locked, record not readable in the list", !FileManager.default.fileExists(atPath: secret.path)
          && item.notes != nil && item.notes!.range(of: mark) == nil)
    let back = try Vault.unlock(item)
    var found = Data(count: mark.count)
    let got = found.withUnsafeMutableBytes { getxattr(back.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, mark.count, 0, 0) }
    check("unlocked with its record", got == mark.count && found == mark && (try? String(contentsOf: back)) == "secret")
    try? FileManager.default.removeItem(at: back)
} catch { check("vault round trip: \(error)", false) }

check("site names", siteName("chase.com") == "chase" && siteName("www.bbc.co.uk") == "bbc" && siteName("Screenshots") == nil)
let listed2 = ###"[{"tag_name":"v1.1","html_url":"https://x.test/a","body":"## New\n- **One** [link](https://x.test)","assets":[]},{"tag_name":"v1.2","html_url":"https://x.test/b","body":"> [!IMPORTANT]\n> # Read","assets":[]},{"tag_name":"v1.0","html_url":"https://x.test/c","body":"old","assets":[]}]"###
let both = Update.newest(Data(listed2.utf8), since: "1.0")
check("notes of skipped versions, without markup \(both?.notes ?? "")",
      both?.version == "1.2" && both?.notes == "Version 1.2\nRead\n\nVersion 1.1\nNew\n• One link")

// Finding a file ends the search.
let search = SearchModel(index: SourceIndex())
search.query = "lantern harbour"
check("searching", search.scanning)
NotificationCenter.default.post(name: .originFound, object: nil)
check("stops once found", !search.scanning)
RunLoop.main.run(until: Date().addingTimeInterval(5))
check("stays stopped", !search.scanning)
search.query = "telescope rings"
check("a new search still runs", search.scanning)

// Rebuilding works after the index was deleted and turned off.
UserDefaults.standard.set(false, forKey: "libraryOn")
UserDefaults.standard.set(true, forKey: "indexingPaused")
Indexer.shared.rebuild()
check("rebuild turns indexing back on", Indexer.on && !Indexer.userPaused && !Indexer.shared.held)
RunLoop.main.run(until: Date().addingTimeInterval(3))

// Pause stops a long file without saving half of it.
var polls = 0
let many = (0..<500).map { Chunk(kind: .text, locator: Double($0), text: "a sentence about harbour lanterns, number \($0)") }
try! "x".write(toFile: "/tmp/long.txt", atomically: true, encoding: .utf8)
let saved = Library.shared.replace(path: "/tmp/long.txt", stamp: "1", chunks: many, keepGoing: { polls += 1; return polls < 5 })
check("a stopped file is not saved", !saved && Library.shared.stamp(of: "/tmp/long.txt") == nil)

// Updating.
var latest: Release?
var fetched = false
Task { latest = try? await Update.fetch(); fetched = true }
wait(30) { fetched }
// GitHub limits unsigned requests from shared build machines; that says nothing about the code.
if latest == nil { print("SKIP reading the latest release: GitHub did not answer") }
else { check("reads the latest release \(latest!.version)", latest!.files[Update.imageName] != nil && latest!.files["SHA256SUMS.txt"] != nil) }
check("compares versions", Update.isNewer("2.10.0", than: "2.9.1") && !Update.isNewer("2.2.0", than: "2.2.0"))

let image = URL(fileURLWithPath: "build/test/new.dmg")
let bytes = try! Data(contentsOf: image)
let sums = Data("\(Update.hash(bytes))  \(Update.imageName)\n".utf8)
let key = Curve25519.Signing.PrivateKey()
let public64 = key.publicKey.rawRepresentation.base64EncodedString()
let signature = Data(try! key.signature(for: sums).base64EncodedString().utf8)
func accepts(_ data: Data, _ signed: Data?, _ known: String?) -> Bool {
    (try? Update.verify(image: data, name: Update.imageName, sums: sums, signature: signed, key: known)) != nil
}
check("good download accepted", accepts(bytes, nil, nil) && accepts(bytes, signature, public64))
check("changed download refused", !accepts(bytes + [0], signature, public64))
check("missing or wrong signature refused", !accepts(bytes, nil, public64)
      && !accepts(bytes, signature, Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()))

let installed = URL(fileURLWithPath: "build/test/installed/Origin.app")
let built = NSDictionary(contentsOfFile: "build/Origin.app/Contents/Info.plist")!
do {
    try Update.install(image: image, over: installed, identifier: built["CFBundleIdentifier"] as! String,
                       version: built["CFBundleShortVersionString"] as! String)
    let now = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
    check("replaces the old app", now?["CFBundleShortVersionString"] as? String == built["CFBundleShortVersionString"] as? String)
} catch { check("replaces the old app: \(error)", false) }

print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
