import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private final class AnalysisFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "example.invalid", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response: String
        let token = "fixture-secret"
        switch url.path {
        case "/v1/chat/completions" where request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token:
            response = #"{"choices":[{"message":{"role":"assistant","content":"F2|单一标的价格上行\nF1|无效引用"},"finish_reason":"stop"}]}"#
        case "/v1/responses" where request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token:
            response = #"""
            {"status":"completed","output":[
              {"type":"reasoning","summary":[]},
              {"type":"message","phase":"commentary","status":"completed","role":"assistant",
               "content":[{"type":"output_text","text":"F2|discard"}]},
              {"type":"message","status":"completed","role":"assistant","phase":"final_answer",
               "content":[{"type":"output_text","text":"F2|单一标的价格上行"}]}]}
            """#
        case "/v1/messages" where request.value(forHTTPHeaderField: "x-api-key") == token:
            response = #"{"content":[{"type":"thinking","thinking":"discard"},{"type":"text","text":"F2|单一标的价格上行"}],"stop_reason":"end_turn"}"#
        case "/probe/chat/completions":
            response = #"{"choices":[{"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}]}"#
        case "/echo/chat/completions":
            response = #"{"choices":[{"message":{"role":"assistant","content":"F2|fixture-secret"}}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class RemoteAnalysisTests: XCTestCase {
    private let key = "fixture-secret"
    private let address = "https://example.invalid"
    private func input() -> InsightRequest {
        let snap = PortfolioSnapshot.empty
        let row = MarketActivity(kind: .move, date: snap.asOf, portfolioID: nil,
                                 symbol: apple, previous: 100, price: 130)
        return InsightRequest(snapshot: snap, topic: .activity, chinese: true, activity: [row])
    }

    private func client() -> RemoteAnalysisClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnalysisFixture.self]
        return RemoteAnalysisClient(configuration: config)
    }

    func testAcceptsBaseAndCompleteEndpoints() throws {
        let api = RemoteAPI.chat
        let full = "https://example.invalid/v1/chat/completions"
        for address in [self.address, self.address + "/v1/", full, full + "/"] {
            XCTAssertEqual(try api.endpoint(address).absoluteString, full)
        }
        let custom = try api.endpoint("https://proxy.invalid:9443/compatible-mode/v1")
        XCTAssertEqual(custom.absoluteString, "https://proxy.invalid:9443/compatible-mode/v1/chat/completions")
        XCTAssertEqual(try RemoteAPI.messages.endpoint(address).path, "/v1/messages")
        XCTAssertEqual(try RemoteAPI.responses.endpoint(address).path, "/v1/responses")
        XCTAssertEqual(try RemoteAPI.responses.endpoint(address + "/v1/responses/").path, "/v1/responses")
        XCTAssertThrowsError(try RemoteAPI.responses.endpoint(full))
    }

    func testRejectsUnsafeDestinationsAndHeaderValues() {
        for address in ["", "example.invalid", "http://example.invalid", "https://example.invalid:70000",
                        "https://user:pw@example.invalid", "https://example.invalid?key=fake",
                        "https://example.invalid/#fake", "https://example.invalid/a/../b",
                        "https://example.invalid/%2e%2e/", "https://example.invalid/with space",
                        "https://example.invalid\\@elsewhere.invalid","https://example.invalid/v1/messages",
                        "https://example.invalid/v1/responses"] {
            XCTAssertThrowsError(try RemoteAPI.chat.endpoint(address), address)
        }
        for key in ["", "bad key", "header\r\nInjected: value"] {
            XCTAssertThrowsError(try RemoteProfile(api: .chat, address: address, model: "demo", key: key))
        }
        XCTAssertThrowsError(try RemoteProfile(api: .chat, address: address, model: " ", key: key))
    }

    func testChangingServiceDoesNotReuseSavedKey() throws {
        let old = try RemoteProfile(api: .chat, address: address, model: "demo", key: key)
        let edited = try RemoteProfile(api: .chat, address: address + "/v1", model: "other", key: "", editing: old)
        XCTAssertEqual(edited.id, old.id)
        let request = try client().makeRequest(profile: edited, input: nil)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
        for change in [address + "/api", address + ":9000", "https://other.invalid"] {
            XCTAssertThrowsError(try RemoteProfile(api: .chat, address: change, model: "demo", key: "", editing: old))
        }
        XCTAssertThrowsError(try RemoteProfile(api: .messages, address: address, model: "demo", key: "", editing: old))
        XCTAssertThrowsError(try RemoteProfile(api: .responses, address: address, model: "demo", key: "", editing: old))
    }

    func testKeychainDocumentRoundTripAndValidation() throws {
        let item = try RemoteProfile(api: .chat, address: address, model: "demo", key: key)
        let record = String(decoding: try JSONEncoder().encode([item]), as: UTF8.self)
        XCTAssertEqual(try RemoteProfile.decodeProfiles(record), [item])
        XCTAssertThrowsError(try RemoteProfile.decodeProfiles(record.replacingOccurrences(of: "https:", with: "http:")))
        let invalid = String(decoding: try JSONEncoder().encode([item,item]), as: UTF8.self)
        XCTAssertThrowsError(try RemoteProfile.decodeProfiles(invalid))
    }

    func testNoUnselectedFactsOrLocalMetadataInAnyProtocol() throws {
        let filtered = input().selecting(["F2"], focus: .verify)
        XCTAssertTrue(filtered.instructions.contains("核实"))
        for api in RemoteAPI.allCases {
            let profile = try RemoteProfile(api: api, address: address, model: "vendor/test", key: key)
            let request = try client().makeRequest(profile: profile, input: filtered)
            let data = try XCTUnwrap(request.httpBody)
            let wire = String(decoding: data, as: UTF8.self)
            for forbidden in [key, apple.code, "F1 |", "130", "预警记录"] { XCTAssertFalse(wire.contains(forbidden)) }
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
            XCTAssertEqual(json["model"] as? String, "vendor/test")
            XCTAssertEqual(json["stream"] as? Bool, false)
            if api == .responses {
                XCTAssertEqual(json["input"] as? String, filtered.prompt)
                XCTAssertEqual(json["instructions"] as? String, filtered.instructions)
                XCTAssertEqual(json["store"] as? Bool, false)
                XCTAssertEqual(json["max_output_tokens"] as? Int, 1536)
                for parameter in ["tools", "messages", "previous_response_id", "conversation", "max_tokens"] {
                    XCTAssertNil(json[parameter])
                }
                XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            } else {
                let messages = try XCTUnwrap(json["messages"] as? [[String:String]])
                XCTAssertEqual(messages.last?["content"], filtered.prompt)
                if api == .messages {
                    XCTAssertEqual(json["system"] as? String, filtered.instructions)
                    XCTAssertEqual(messages.count, 1)
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                    XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                } else {
                    XCTAssertEqual(messages.first?["content"], filtered.instructions)
                    XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
                }
            }
            let test = try client().makeRequest(profile: profile, input: nil)
            let testText = String(decoding: try XCTUnwrap(test.httpBody), as: UTF8.self)
            XCTAssertTrue(testText.contains("Reply with OK."))
            XCTAssertFalse(testText.contains("F2"))
            XCTAssertThrowsError(try client().makeRequest(profile: profile, input: filtered.selecting([], focus: .risk)))
        }
    }

    func testEndToEndWithSessionScopedFixturesOnly() async throws {
        for api in RemoteAPI.allCases {
            let profile = try RemoteProfile(api: api, address: address, model: "demo", key: key)
            let value = input().selecting(["F2"], focus: .risk)
            let result = try await client().explain(value, using: profile)
            XCTAssertEqual(result.map(\.id), ["F2"])
            XCTAssertEqual(result.first?.fact.localSymbol, apple)
            XCTAssertEqual(result.first?.explanation, "单一标的价格上行")
        }
    }

    func testResponsesRejectPartialRefusedToolAndNonAssistantOutputs() throws {
        let sample = #"{"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"F2|valid"}]}"#
        func answer(_ item: String, status: String = "completed") throws -> String {
            let json = #"{"status":"\#(status)","output":[\#(item)]}"#
            return try client().decode(Data(json.utf8), status: 200, api: .responses)
        }
        XCTAssertEqual(try answer(sample), "F2|valid")
        XCTAssertThrowsError(try answer(sample, status: "incomplete"))
        for (old, new) in [("message", "function_call"), ("assistant", "user"),
                           ("completed", "incomplete"), ("output_text", "refusal")] {
            XCTAssertThrowsError(try answer(sample.replacingOccurrences(of: old, with: new)))
        }
        XCTAssertThrowsError(try answer(#"{"type":"reasoning","summary":[]}"#))
    }

    func testEchoedCredentialIsNeverDisplayed() async throws {
        let p = try RemoteProfile(api: .chat, address: address + "/echo", model: "demo", key: key)
        do {
            _ = try await client().explain(input(), using: p)
            XCTFail("Echoed credential")
        } catch AnalysisFailure.invalidOutput {}
    }

    func testSafeErrorsRejectRedirectsIncompleteAndOversizedResponses() {
        let statuses: [Int:RemoteFailure] = [307:.redirect,401:.authentication,403:.authentication,
                                            404:.notFound,429:.limited,502:.service]
        for (status, expected) in statuses {
            XCTAssertThrowsError(try client().decode(Data(key.utf8), status: status, api: .chat)) {
                XCTAssertEqual($0 as? RemoteFailure, expected)
                XCTAssertFalse($0.localizedDescription.contains(self.key))
            }
        }
        let cut = Data(#"{"choices":[{"finish_reason":"length","message":{"role":"assistant","content":"F1|partial"}}]}"#.utf8)
        for bad in [cut, Data("{}".utf8), Data(repeating: 32, count: 262145)] {
            XCTAssertThrowsError(try client().decode(bad, status: 200, api: .chat))
        }
    }
}

extension RemoteAnalysisTests {
    func testProbeRejectsArbitraryNonemptyReplies() async throws {
        let valid = try RemoteProfile(api: .chat, address: address + "/probe", model: "demo", key: key)
        try await client().check(valid)
        for api in RemoteAPI.allCases {
            let profile = try RemoteProfile(api: api, address: address, model: "demo", key: key)
            do {
                try await client().check(profile)
                XCTFail("Expected a connection-test acknowledgment")
            } catch AnalysisFailure.invalidOutput {}
        }
    }

    func testRejectsToolAndRefusalFieldsEvenAlongsideValidText() throws {
        for extra in [#""tool_calls":[{}]"#, #""function_call":{}"#, #""refusal":"no""#] {
            let json = #"{"choices":[{"message":{"role":"assistant","content":"F1|WHY",\#(extra)}}]}"#
            XCTAssertThrowsError(try client().decode(Data(json.utf8), status: 200, api: .chat))
        }
        for type in ["tool_use", "server_tool_use", "refusal", "unknown"] {
            let json = #"{"role":"assistant","content":[{"type":"text","text":"F1|WHY"},{"type":"\#(type)"}]}"#
            XCTAssertThrowsError(try client().decode(Data(json.utf8), status: 200, api: .messages))
        }
        let wrong = #"{"role":"user","content":[{"type":"text","text":"F1|WHY"}]}"#
        XCTAssertThrowsError(try client().decode(Data(wrong.utf8), status: 200, api: .messages))
    }
}
