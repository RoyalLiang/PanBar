import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum RemoteAPI: String, Codable, CaseIterable, Sendable, Identifiable {
    case chat, responses, messages
    var id: Self { self }
    var title: String {
        switch self {
        case .chat: return "OpenAI · Chat Completions"
        case .responses: return "OpenAI · Responses"
        case .messages: return "Anthropic · Messages"
        }
    }
    var suffix: String {
        switch self {
        case .chat: return "/chat/completions"
        case .responses: return "/responses"
        case .messages: return "/messages"
        }
    }

    /// Accept a base URL or the full route. Never turn query strings, credentials
    /// or ambiguous paths into a destination for a bearer token.
    func endpoint(_ input: String) throws -> URL {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 1024, value.utf8.allSatisfy({ (33...126).contains($0) }),
              !value.contains("\\"), !value.contains("%"),
              var parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
              !parts.percentEncodedPath.contains("%"),
              !parts.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
        else { throw RemoteFailure.endpoint }
        parts.scheme = "https"
        parts.host = host.lowercased()
        var path = parts.path
        while path.last == "/" { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix(suffix) {
            guard !RemoteAPI.allCases.contains(where: { path.hasSuffix($0.suffix) }) else {
                throw RemoteFailure.endpoint
            }
            path += suffix
        }
        parts.path = path
        guard let url = parts.url, url.host == host.lowercased() else { throw RemoteFailure.endpoint }
        return url
    }
}

enum RemoteFailure: LocalizedError, Equatable {
    case endpoint, model, key, keychain, authentication, notFound, limited, redirect, network, service, timeout
    var errorDescription: String? {
        switch self {
        case .endpoint: return L("remote.endpointError")
        case .model: return L("remote.modelError")
        case .key: return L("remote.keyError")
        case .keychain: return L("remote.keychainError")
        case .authentication: return L("remote.authError")
        case .notFound: return L("remote.notFound")
        case .limited: return L("remote.limited")
        case .redirect: return L("remote.redirect")
        case .network: return L("remote.network")
        case .service: return L("remote.serviceError")
        case .timeout: return L("remote.timeout")
        }
    }
}

/// This document is stored exclusively in the app's Keychain item. Keep it
/// outside the settings database, backup bundles and sync packets.
struct RemoteProfile: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let api: RemoteAPI
    let endpoint: URL
    let model: String
    fileprivate let key: String
    // A saved edit, including a key change, invalidates prior background grants.
    // Legacy Keychain entries have no revision until their first edit.
    private let revision: UUID?
    var authorizationID: UUID { revision ?? id }

    init(api: RemoteAPI, address: String, model: String, key: String, editing old: Self? = nil) throws {
        let destination = try api.endpoint(address)
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, name.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw RemoteFailure.model }
        var secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if secret.isEmpty, let old, old.api == api, old.endpoint == destination { secret = old.key }
        guard !secret.isEmpty, secret.utf8.count <= 4096,
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RemoteFailure.key }
        id = old?.id ?? UUID()
        revision = UUID()
        self.api = api
        self.endpoint = destination
        self.model = name
        self.key = secret
    }

    var label: String { (endpoint.host ?? "") + " · " + model + " · " + api.suffix.dropFirst() }

    static func decodeProfiles(_ value: String) throws -> [Self] {
        let profiles = try JSONDecoder().decode([Self].self, from: Data(value.utf8))
        guard Set(profiles.map(\.id)).count == profiles.count else { throw RemoteFailure.keychain }
        for p in profiles {
            let checked = try Self(api: p.api, address: p.endpoint.absoluteString, model: p.model, key: p.key)
            guard checked.endpoint == p.endpoint, checked.key == p.key, checked.model == p.model
            else { throw RemoteFailure.keychain }
        }
        return profiles
    }
}

struct RemoteAnalysisClient {
    private let configuration: URLSessionConfiguration
    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    private struct Message: Codable { let role: String; let content: String }
    private struct Payload: Encodable {
        let model: String
        let system: String?
        let messages: [Message]
        let max_tokens: Int?
        let max_completion_tokens: Int?
        let stream = false
    }
    private struct ResponsesPayload: Encodable {
        let model: String
        let instructions: String
        let input: String
        let max_output_tokens: Int
        let store = false
        let stream = false
    }
    private struct ResponsesReply: Decodable {
        struct Item: Decodable {
            struct Part: Decodable { let type: String; let text: String? }
            let type: String
            let role: String?
            let phase: String?
            let status: String?
            let content: [Part]?
        }
        let status: String
        let output: [Item]

        /// Do not display tool calls, refusals, commentary, or reasoning items.
        func answer() throws -> String {
            guard status == "completed" else { throw AnalysisFailure.invalidOutput }
            var lines: [String] = []
            for item in output where item.type != "reasoning" {
                if item.type == "message" && item.phase == "commentary" { continue }
                guard item.type == "message", item.phase == nil || item.phase == "final_answer",
                      item.status == "completed", item.role == "assistant",
                      let parts = item.content, !parts.isEmpty else { throw AnalysisFailure.invalidOutput }
                for part in parts {
                    guard part.type == "output_text", let text = part.text else { throw AnalysisFailure.invalidOutput }
                    lines.append(text)
                }
            }
            return lines.joined(separator: "\n")
        }
    }
    private struct ChatReply: Decodable {
        struct Reply: Decodable {
            struct Tool: Decodable {}
            let role, content: String
            let refusal: String?
            let tool_calls: [Tool]?
            let function_call: Tool?
        }
        struct Choice: Decodable { let message: Reply; let finish_reason: String? }
        let choices: [Choice]
    }
    private struct MessagesReply: Decodable {
        struct Block: Decodable { let type: String; let text: String? }
        let content: [Block]
        let stop_reason: String?
        let role: String?
    }

    // A connection test never has access to the portfolio or the current preview.
    func makeRequest(profile: RemoteProfile, input: InsightRequest?) throws -> URLRequest {
        if let input, input.facts.isEmpty { throw AnalysisFailure.noEvidence }
        let prompt = input?.prompt ?? "Reply with OK."
        let instructions = input?.instructions ?? "Connection test. Answer in plain text."
        var request = URLRequest(url: profile.endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: input == nil ? 30 : 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let encoder = JSONEncoder()
        if profile.api == .messages {
            request.setValue(profile.key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer " + profile.key, forHTTPHeaderField: "Authorization")
        }
        switch profile.api {
        case .responses:
            let payload = ResponsesPayload(model: profile.model, instructions: instructions, input: prompt,
                                           max_output_tokens: input == nil ? 256 : 1536)
            request.httpBody = try encoder.encode(payload)
        case .chat, .messages:
            let chat = profile.api == .chat
            let official = chat && profile.endpoint.host == "api.openai.com"
            let limit = input == nil ? (official ? 256 : 32) : 1536
            var messages: [Message] = []
            if chat { messages.append(Message(role: "system", content: instructions)) }
            messages.append(Message(role: "user", content: prompt))
            let payload = Payload(model: profile.model, system: chat ? nil : instructions, messages: messages,
                                  max_tokens: official ? nil : limit, max_completion_tokens: official ? limit : nil)
            request.httpBody = try encoder.encode(payload)
        }
        return request
    }

    func check(_ profile: RemoteProfile) async throws {
        let value = try await send(profile, input: nil)
        guard ["OK", "OK.", "OK。"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) else {
            throw AnalysisFailure.invalidOutput
        }
    }

    func explain(_ input: InsightRequest, using profile: RemoteProfile) async throws -> [InsightFinding] {
        let raw = try await send(profile, input: input)
        return try input.interpret(raw)
    }

    private func send(_ profile: RemoteProfile, input: InsightRequest?) async throws -> String {
        try Task.checkCancellation()
        let request = try makeRequest(profile: profile, input: input)
        let session = AnalysisTransport.session(configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url == profile.endpoint else {
                throw RemoteFailure.redirect
            }
            let result = try decode(data, status: http.statusCode, api: profile.api)
            guard !result.contains(profile.key) else { throw AnalysisFailure.invalidOutput }
            return result
        } catch let error as RemoteFailure { throw error }
        catch let error as AnalysisFailure { throw error }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .timedOut { throw RemoteFailure.timeout }
        catch {
            try Task.checkCancellation()
            throw RemoteFailure.network
        }
    }

    func decode(_ data: Data, status: Int, api: RemoteAPI) throws -> String {
        switch status {
        case 200: break
        case 300..<400: throw RemoteFailure.redirect
        case 401, 403: throw RemoteFailure.authentication
        case 404: throw RemoteFailure.notFound
        case 429: throw RemoteFailure.limited
        default: throw RemoteFailure.service
        }
        guard data.count <= 256 * 1024 else { throw AnalysisFailure.invalidOutput }
        let result: String
        let decoder = JSONDecoder()
        switch api {
        case .chat:
            guard let reply = try? decoder.decode(ChatReply.self, from: data),
                  reply.choices.count == 1, let choice = reply.choices.first,
                  choice.message.role == "assistant", choice.message.refusal == nil,
                  choice.message.tool_calls?.isEmpty != false, choice.message.function_call == nil,
                  choice.finish_reason == nil || choice.finish_reason == "stop"
            else { throw AnalysisFailure.invalidOutput }
            result = choice.message.content
        case .responses:
            guard let reply = try? decoder.decode(ResponsesReply.self, from: data) else {
                throw AnalysisFailure.invalidOutput
            }
            result = try reply.answer()
        case .messages:
            guard let reply = try? decoder.decode(MessagesReply.self, from: data),
                  reply.role == nil || reply.role == "assistant",
                  reply.content.allSatisfy({ block in
                      switch block.type {
                      case "text": return block.text != nil
                      case "thinking", "redacted_thinking": return true
                      default: return false
                      }
                  }),
                  reply.stop_reason == nil || reply.stop_reason == "end_turn" || reply.stop_reason == "stop_sequence"
            else { throw AnalysisFailure.invalidOutput }
            result = reply.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
        }
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AnalysisFailure.invalidOutput
        }
        return result
    }
}
