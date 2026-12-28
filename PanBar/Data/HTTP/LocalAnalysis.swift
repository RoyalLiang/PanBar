import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

enum LocalModel: String, CaseIterable, Sendable, Identifiable {
    case system
    case qwen = "qwen2.5:3b"
    case gemma = "gemma3:4b"
    case llama = "llama3.2:3b"

    var id: String { rawValue }
    var title: String { self == .system ? L("ai.system") : "Ollama · " + rawValue }

    func explain(_ input: InsightRequest) async throws -> [InsightFinding] {
        guard !input.facts.isEmpty else { throw AnalysisFailure.noEvidence }
        try Task.checkCancellation()
        let reply: String
        if self == .system {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                guard case .available = SystemLanguageModel.default.availability else {
                    throw AnalysisFailure.unavailable
                }
                let session = LanguageModelSession(instructions: input.instructions)
                let response = try await session.respond(to: input.prompt)
                reply = response.content
            } else { throw AnalysisFailure.unavailable }
            #else
            throw AnalysisFailure.unavailable
            #endif
        } else {
            reply = try await OllamaClient().generate(model: self, input: input)
        }
        try Task.checkCancellation()
        return try input.interpret(reply)
    }
}

final class AnalysisTransport: NSObject, URLSessionTaskDelegate {
    static func session(_ config: URLSessionConfiguration) -> URLSession {
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: AnalysisTransport(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct OllamaClient {
    private struct Request: Encodable {
        let model: String
        let system: String
        let prompt: String
        let stream = false
        let options = ["temperature": 0, "num_predict": 350]
    }
    private struct Reply: Decodable { let response: String }

    func makeRequest(model: LocalModel, input: InsightRequest) throws -> URLRequest {
        guard model != .system, !input.facts.isEmpty else { throw AnalysisFailure.noEvidence }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(model: model.rawValue, system: input.instructions,
                                                           prompt: input.prompt))
        return request
    }

    func generate(model: LocalModel, input: InsightRequest) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                           "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        let session = AnalysisTransport.session(config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: makeRequest(model: model, input: input))
        return try decode(data, status: (response as? HTTPURLResponse)?.statusCode)
    }

    func decode(_ data: Data, status: Int?) throws -> String {
        if status == 404 { throw AnalysisFailure.modelMissing }
        guard status == 200, data.count < 256 * 1024 else { throw AnalysisFailure.localServer }
        guard let value = try? JSONDecoder().decode(Reply.self, from: data) else { throw AnalysisFailure.invalidOutput }
        return value.response
    }
}
