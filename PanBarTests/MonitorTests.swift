import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private struct MockTapeFeed: ResearchFeed {
    let sample: TradeSample
    func fetch(_ source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) async throws -> FeedBatch {
        FeedBatch(.prints(sample))
    }
}
final class MonitorTests: XCTestCase {
    let now = QuoteClock.compact("20260605100500", market: .a)!
    let clock = MarketClock()
    private func plan(_ seconds: Int = 15) -> RelayPlan {
        let pref = ProviderPreference(
            order: [.tencent, .finnhub, .eastmoney, .sina], enabled: [.tencent: true, .sina: true, .finnhub: true])
        return RelayPlan(symbols: [mainland], settings: WatchSettings(), preferences: [.a: pref], interval: seconds)
    }
    func testExportDoesNotEnableNewProvidersOrSecretBackedFeeds() throws {
        let selected = plan()
        XCTAssertTrue(selected.valid)
        XCTAssertEqual(selected.sources["a"], [.tencent, .sina])
        let data = try JSONEncoder().encode(selected)
        let copy = try JSONDecoder().decode(RelayPlan.self, from: data)
        XCTAssertEqual(copy.symbols, [mainland])
        XCTAssertFalse(plan(1).valid)
        XCTAssertFalse(plan(310).valid)
        let malformed = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "tencent", with: "finnhub")
        XCTAssertFalse(try JSONDecoder().decode(RelayPlan.self, from: Data(malformed.utf8)).valid)
    }
    func testCoverageDebouncesGapsAndSkipsScheduledBreaks() {
        var state = WatchCoverage()
        func observe(_ delta: TimeInterval, _ ok: Bool = false) -> WatchCoverage.Transition? {
            state.observe([mainland], fresh: ok ? [mainland] : [], at: now.addingTimeInterval(delta))
        }
        XCTAssertNil(observe(0))
        XCTAssertNil(observe(30))
        XCTAssertNil(observe(59))
        XCTAssertEqual(observe(60), .gap)
        XCTAssertNil(observe(100))
        XCTAssertEqual(observe(105, true), .recovered)
        XCTAssertNil(observe(110, true))
        XCTAssertNil(observe(120))
        XCTAssertNil(observe(140))
        XCTAssertEqual(observe(220), .gap)
        let lunch = QuoteClock.compact("20260605120000", market: .a)!
        let active = WatchCoverage.open([mainland], clock: clock, at: lunch)
        XCTAssertTrue(active.isEmpty)
        XCTAssertNil(state.observe(active, fresh: [], at: lunch))
        XCTAssertFalse(state.confirmed)
    }

    func testDelayedShorterFinalSampleCannotReplaceGoodData() async throws {
        let f = ResearchFixture()
        let day = try XCTUnwrap(f.grid.last)
        let row = TradePrint(seconds: 53999, price: 50, shares: 100, side: .unknown)
        let good = TradeSample(day: day, trades: [row, row])
        let old = ResearchBook(scope: Portfolio.defaultID, symbol: mainland)
        let saved = try await old.refreshing(
            [.sina], now: f.now, calendar: f.grid, feed: MockTapeFeed(sample: good), manual: true)
        XCTAssertEqual(saved.tape, good)
        let short = TradeSample(day: day, trades: [row])
        let kept = try await saved.refreshing(
            [.sina], now: f.now, calendar: f.grid, feed: MockTapeFeed(sample: short), manual: true)
        XCTAssertEqual(kept.status(.prints).issue, .partial)
        XCTAssertEqual(kept.tape, good)
        XCTAssertEqual(kept.status(.prints).accepted, 2)
    }
    func testTransportRetriesOnlyInterruptedSampleAndBacksOff() async throws {
        var sizes = [Bool]()
        let result = try await MarketResearchFeed.attempt(allowCompactRetry: true, wait: 1) { compact in
            sizes.append(compact)
            if !compact { throw URLError(.timedOut) }
            return FeedBatch(.bars([]))
        }
        XCTAssertEqual(result.inputCount, 0)
        XCTAssertEqual(sizes, [false, true])
        for issue in [FeedIssue.identity, .limited, .noRows] {
            sizes = []
            do {
                _ = try await MarketResearchFeed.attempt(allowCompactRetry: true, wait: 1) { compact in
                    sizes.append(compact)
                    throw issue
                }
                XCTFail("Refusal hidden")
            } catch { XCTAssertEqual(error as? FeedIssue, issue) }
            XCTAssertEqual(sizes, [false])
        }
        var book = ResearchBook(scope: nil, symbol: mainland)
        for (n, seconds) in [180, 600, 1800, 1800].enumerated() {
            book.feeds = [
                ResearchFile.prints.rawValue: FeedStatus(
                    tried: .sina, attempted: now, issue: .network, consecutiveFailures: n + 1,
                    requestedDay: "2026-06-04")
            ]
            XCTAssertEqual(book.nextAttempt(.sina, day: "2026-06-04"), now.addingTimeInterval(TimeInterval(seconds)))
            XCTAssertTrue(book.due(.sina, day: "2026-06-05", now: now))
        }
        book.feeds?[ResearchFile.prints.rawValue]?.issue = .limited
        XCTAssertFalse(book.due(.sina, day: "2026-06-05", now: now))
    }

    func testLateAIReviewIsExcludedFromHistoricalSignals() throws {
        let desk = DeskFixture()
        let observations = SignalObservation.history(desk.plan(), calendar: desk.f.grid)
        let signal = try XCTUnwrap(observations.first { $0.tracked > 1 && !$0.weekly })
        let next = try XCTUnwrap(signal.nextOpen)
        func report(_ time: Date, remote: Bool = true) -> AgentReport {
            AgentReport(
                id: "test", symbol: signal.symbol, cycle: .daily, day: signal.day, generated: time, style: .trend,
                threshold: 8, drawdown: nil, range: nil, setup: signal.setup, retest: nil, counterpoint: nil,
                sections: [], remote: remote, revision: 1)
        }
        XCTAssertTrue(signal.reviewed(by: report(next.addingTimeInterval(-1))))
        XCTAssertFalse(signal.reviewed(by: report(next)))
        XCTAssertFalse(signal.reviewed(by: report(next.addingTimeInterval(-1), remote: false)))
    }
}

#if SWIFT_PACKAGE
private final class DeliveryMock: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let ok =
            request.httpMethod == "POST" && url.path == "/accepted"
            && request.value(forHTTPHeaderField: "Content-Type") == "application/json"
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: url, statusCode: ok ? 204 : 429, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension MonitorTests {
    func testRelayPersistsDailyDedupAndExpiresDelivery() throws {
        var state = RelayState()
        let live = quote(mainland, price: 104, previous: 100, at: now)
        state.observe(plan: plan(), ticks: [mainland: live], at: now, clock: clock)
        XCTAssertEqual(state.queue.map(\.type), ["rise"])
        var copy = try JSONDecoder().decode(RelayState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(copy.queue.first?.id, state.queue.first?.id)
        copy.queue = []
        copy.observe(plan: plan(), ticks: [mainland: live], at: now, clock: clock)
        XCTAssertTrue(copy.queue.isEmpty)
        state.observe(plan: plan(), ticks: [mainland: live], at: now.addingTimeInterval(301), clock: clock)
        XCTAssertTrue(state.queue.isEmpty)
    }
    func testRelayFailsClosedForNonHTTPSAndWebhookRefusal() async throws {
        XCTAssertNil(PanBarMonitor.endpoint("http://example.invalid"))
        XCTAssertNil(PanBarMonitor.endpoint("https://user@host.invalid/webhook"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeliveryMock.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let message = RelayMessage(id: "test", time: now, type: "gap", symbol: nil, ratio: nil, missing: 1)
        try await PanBarMonitor.send(
            [message], to: URL(string: "https://example.invalid/accepted")!, session: session)
        do {
            try await PanBarMonitor.send(
                [message], to: URL(string: "https://example.invalid/refused")!, session: session)
            XCTFail("Rate limit treated as success")
        } catch {}
    }
}
#endif
