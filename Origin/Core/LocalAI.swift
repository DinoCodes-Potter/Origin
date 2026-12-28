import Combine
import Foundation

/// Models the person already runs on this Mac (Ollama, LM Studio, llama.cpp, or any server that speaks
/// the OpenAI API). Only addresses on this Mac are accepted, so excerpts of files never leave it.
final class LocalAI: ObservableObject {
    static let shared = LocalAI()
    static let standard = "http://127.0.0.1:11434"

    static var address: String { UserDefaults.standard.string(forKey: "localURL") ?? standard }
    /// The model that writes answers. Nil means Origin's own.
    static var llm: String? { name("localLLM") }
    /// The model that searches by meaning.
    static var embedder: String? { name("localEmbedder") }

    private static func name(_ key: String) -> String? {
        let value = UserDefaults.standard.string(forKey: key) ?? ""
        return value.isEmpty ? nil : value
    }

    @Published var server = LocalAI.address {
        didSet { UserDefaults.standard.set(server, forKey: "localURL") }
    }
    @Published var answerModel = LocalAI.llm ?? "" {
        didSet { UserDefaults.standard.set(answerModel, forKey: "localLLM") }
    }
    @Published private(set) var found: [String] = []
    @Published private(set) var note: String?
    /// Set while the model used for search isn't answering.
    @Published private(set) var searchProblem: String?

    func searching(worked: Bool) {
        DispatchQueue.main.async {
            let text = worked ? nil : "Your search model isn't answering. Check that its server is running. Name and word search still work."
            if self.searchProblem != text { self.searchProblem = text }
        }
    }

    static func url(_ path: String, on address: String = LocalAI.address) -> URL? {
        var base = address.trimmingCharacters(in: .whitespaces)
        if !base.contains("://") { base = "http://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
        guard let parts = URLComponents(string: base), parts.scheme == "http" || parts.scheme == "https",
              let host = parts.host?.lowercased(), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
        else { return nil }
        return URL(string: base + path)
    }

    /// Ollama can also list models that run on its company's servers. Those would send file text away.
    static func isRemote(_ model: String) -> Bool { model.hasSuffix("-cloud") || model.hasSuffix(":cloud") }

    static func models(on address: String = LocalAI.address) async -> [String]? {
        guard let url = url("/v1/models", on: address),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { return nil }
        return rows.compactMap { $0["id"] as? String }.filter { !isRemote($0) }.sorted()
    }

    func refresh() {
        note = "Looking…"
        let address = server
        Task { @MainActor in
            guard Self.url("", on: address) != nil else {
                note = "Use an address on this Mac, such as \(Self.standard)."
                return
            }
            let list = await Self.models(on: address)
            found = list ?? []
            note = list == nil ? "No server answered. Check that Ollama or LM Studio is running."
                : found.isEmpty ? "The server has no models on this Mac." : nil
        }
    }

    static func request(_ path: String, _ body: [String: Any]) -> URLRequest? {
        guard let url = url(path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// One whole reply, for short jobs.
    static func complete(_ prompt: String) async -> String? {
        guard let model = llm, !isRemote(model),
              let request = request("/v1/chat/completions",
                                    ["model": model, "messages": [["role": "user", "content": prompt]], "stream": false]),
              let (data, _) = try? await URLSession.shared.data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String else { return nil }
        return withoutThinking(text)
    }

    /// Some servers leave a model's working-out in the reply.
    static func withoutThinking(_ text: String) -> String {
        guard text.contains("<think>") else { return text }
        guard let end = text.range(of: "</think>") else { return "" }
        return String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
