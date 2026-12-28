import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class AnalysisTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-06-05T19:00:00Z")!
    private func snapshot() -> PortfolioSnapshot {
        let holding = Holding(symbol: apple, name: "DO NOT SHARE", quantity: 9876, costPrice: 113,
                              industry: "PRIVATE INDUSTRY")
        let input = PortfolioInputs(holdings: [holding], watchlist: [], alertSymbols: [], baseCurrency: .usd)
        var value = PortfolioService.assemble(input, updates: [apple: quote(apple, at: now)],
                                              cached: [:], converter: .empty, now: now)
        value.portfolioName = "PRIVATE ACCOUNT"
        value.portfolioID = UUID()
        return value
    }

    func testOnlyAnonymizedFactsReachLoopback() throws {
        let snap = snapshot()
        for topic in [InsightTopic.profit, .risk] {
            let value = InsightRequest(snapshot: snap, topic: topic, chinese: false)
            XCTAssertTrue(value.facts.contains { $0.localSymbol == apple })
            XCTAssertTrue(value.prompt.contains(topic == .profit ? "4.35%" : "100.00%"))
            let request = try OllamaClient().makeRequest(model: .qwen, input: value)
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/generate")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let data = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["stream"] as? Bool, false)
            XCTAssertEqual(json["model"] as? String, "qwen2.5:3b")
            XCTAssertEqual(json["prompt"] as? String, value.prompt)
            XCTAssertEqual(json["system"] as? String, value.instructions)
            let wire = String(decoding: data, as: UTF8.self)
            for secret in [apple.code, "PRIVATE", "DO NOT SHARE", "9876", snap.portfolioID!.uuidString] {
                XCTAssertFalse(wire.contains(secret))
            }
        }
    }

    func testRiskUsesOnlyObservedClosesInTheSelectedPortfolio() {
        let snap = snapshot()
        func sample(_ day: String, _ profit: Decimal, _ scope: UUID?) -> SessionReturn {
            SessionReturn(portfolioID: scope, market: .us, day: day, profit: profit, capital: 100, benchmarks: [:])
        }
        let risk = InsightRequest(snapshot: snap, topic: .risk, chinese: false, sessions: [
            sample("2026-06-01", 10, snap.portfolioID), sample("2026-06-02", -20, snap.portfolioID),
            sample("2026-06-03", -50, UUID()), sample("2026-06-08", -90, snap.portfolioID)
        ])
        XCTAssertTrue(risk.prompt.contains("across 2 observed closes 20.00%"))
    }

    func testStaleValuationCannotBecomeAWeight() {
        var snap = snapshot()
        snap.cachedSymbols = [apple]
        let risk = InsightRequest(snapshot: snap, topic: .risk, chinese: true)
        XCTAssertTrue(risk.prompt.contains("无法确认集中度"))
        XCTAssertFalse(risk.prompt.contains("%"))
        XCTAssertNil(risk.facts.first?.localSymbol)
    }

    func testOnlyMatchingScopeAndTimeAreIncluded() throws {
        let snap = snapshot()
        let sample = MarketActivity(kind: .move, date: now, portfolioID: snap.portfolioID,
                                    symbol: apple, previous: 100, price: 95)
        let old = MarketActivity(kind: .move, date: now.addingTimeInterval(-86401), portfolioID: snap.portfolioID,
                                 symbol: microsoft, previous: 100, price: 85)
        let other = MarketActivity(kind: .move, date: now, portfolioID: UUID(),
                                   symbol: microsoft, previous: 100, price: 80)
        let future = MarketActivity(kind: .gap, date: now.addingTimeInterval(1), portfolioID: snap.portfolioID)
        let alert = AlertEvent(alertID: UUID(), date: now, symbol: apple, price: 90, changePct: -0.1,
                               evidence: AlertEvidence(reason: "PRIVATE TEXT", portfolioID: UUID(),
                                                       quoteDate: now, provider: nil))
        let summary = InsightRequest(snapshot: snap, topic: .activity, chinese: false,
                                     activity: [old, sample, other, future], triggers: [alert])
        XCTAssertEqual(summary.facts.count, 2)
        XCTAssertTrue(summary.prompt.contains("Alerts 0, sampling gaps 0"))
        XCTAssertTrue(summary.prompt.contains("-5.00%"))
        XCTAssertFalse(summary.prompt.contains("PRIVATE"))
        XCTAssertEqual(try summary.interpret("F2 | Unusual downside movement.").first?.fact.localSymbol, apple)
    }

    func testExplanationRequiresEvidenceAndRejectsExtraNumbersOrLinks() throws {
        let value = InsightRequest(snapshot: snapshot(), topic: .profit, chinese: true)
        let reply = "F123|不存在\nF1|额外数字 30%\nF1|https://example.org\nF2|存在贡献\nF2|重复\nF1|整体为正"
        let accepted = try value.interpret(reply)
        XCTAssertEqual(accepted.map(\.id), ["F2", "F1"])
        XCTAssertEqual(accepted.map(\.explanation), ["存在贡献", "整体为正"])
        XCTAssertEqual(try value.interpret("F2|单一标的贡献明显").count, 1)
        XCTAssertThrowsError(try value.interpret("F2|贡献１２"))
        XCTAssertThrowsError(try value.interpret("F2|额外的|字段"))
        XCTAssertThrowsError(try value.interpret("Missing evidence\nF9|unknown"))
    }

    func testResponseValidationAndNoData() throws {
        let client = OllamaClient()
        let empty = InsightRequest(snapshot: .empty, topic: .activity, chinese: true)
        XCTAssertThrowsError(try client.makeRequest(model: .gemma, input: empty))
        XCTAssertThrowsError(try client.makeRequest(model: .system, input: empty))
        let example = Data(#"{"response":"F1|Signed change."}"#.utf8)
        XCTAssertEqual(try client.decode(example, status: 200), "F1|Signed change.")
        for status in [302, 404, 500] { XCTAssertThrowsError(try client.decode(example, status: status)) }
        XCTAssertThrowsError(try client.decode(Data("{}".utf8), status: 200))
        XCTAssertThrowsError(try client.decode(Data(repeating: 0, count: 262144), status: 200))
    }
}
