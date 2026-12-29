import XCTest

#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private actor TestMainlandFeed: QuoteProvider {
    let id: String
    let supportedMarkets: Set<Market> = [.a]
    private var ticks: [Quote]
    private(set) var requests = 0
    init(_ provider: ProviderID, _ ticks: [Quote]) {
        id = provider.rawValue
        self.ticks = ticks
    }
    func failNext() { ticks = [] }
    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        requests += 1
        guard !ticks.isEmpty else { throw HTTPError.badStatus(429) }
        let item = ticks.count == 1 ? ticks[0] : ticks.removeFirst()
        return [item.symbol: item]
    }
}

final class QuoteGateTests: XCTestCase {
    private let now = QuoteClock.compact("20260605100500", market: .a)!
    private func tick(
        _ price: Decimal, _ age: TimeInterval = 0, previous: Decimal = 100, high: Decimal? = nil, low: Decimal? = nil,
        open: Decimal? = nil, volume: Decimal? = nil
    ) -> Quote {
        Quote(
            symbol: mainland, name: "fixture", price: price, prevClose: previous, open: open, high: high, low: low,
            volume: volume, currency: mainland.market.defaultCurrency, timestamp: now.addingTimeInterval(-age),
            isClosed: false)
    }
    private func router(
        _ primary: TestMainlandFeed, _ secondary: TestMainlandFeed, enabled: Bool = true, date: Date? = nil
    ) -> ProviderOrchestrator {
        let at = date ?? now
        let pref = ProviderPreference(order: [.tencent, .sina], enabled: [.tencent: true, .sina: enabled])
        return ProviderOrchestrator(
            providers: [.tencent: primary, .sina: secondary], preferences: [.a: pref], now: { at })
    }

    func testRejectsImpossibleRangeAndVolumeButAllowsAbsentOptionalFields() {
        XCTAssertTrue(tick(100).isValid)
        XCTAssertFalse(tick(101, high: 100).isValid)
        XCTAssertFalse(tick(99, low: 100).isValid)
        XCTAssertFalse(tick(99, high: 100, open: 101).isValid)
        XCTAssertFalse(tick(100, volume: -1).isValid)
    }

    func testExchangeClockCannotRegressOrChangeAtSameTime() {
        var gate = MainlandQuoteGate()
        XCTAssertTrue(gate.approve(tick(100, 4), source: .tencent, now: now))
        XCTAssertFalse(gate.approve(tick(99, 5), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(99, 4), source: .sina, now: now))
        XCTAssertTrue(gate.approve(tick(100, 4), source: .sina, now: now))
        XCTAssertTrue(gate.approve(tick(101), source: .tencent, now: now))
    }

    func testSingleSourceExtremeRequiresANewerTickAndExpires() {
        var gate = MainlandQuoteGate()
        XCTAssertFalse(gate.approve(tick(110, 6), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(110, 6), source: .sina, now: now))
        XCTAssertTrue(gate.approve(tick(110, 5), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(105, 4), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(105, -12), source: .tencent, now: now.addingTimeInterval(12)))
        XCTAssertTrue(gate.approve(tick(105, -13), source: .tencent, now: now.addingTimeInterval(13)))
        XCTAssertFalse(gate.approve(tick(109, 40), source: .tencent, now: now))
    }

    func testRevisedPreviousCloseNeedsIndependentConfirmation() {
        var gate = MainlandQuoteGate()
        XCTAssertTrue(gate.approve(tick(100, 6), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(100, 5, previous: 98), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(100, 3, previous: 98), source: .sina, now: now))
        XCTAssertFalse(gate.approve(tick(100, 2, previous: 97), source: .tencent, now: now))
        XCTAssertTrue(gate.approve(tick(100, 1, previous: 98), source: .tencent, now: now))
    }

    func testBadSessionHighCannotCreateFalseDrawdown() {
        var gate = MainlandQuoteGate()
        XCTAssertTrue(gate.approve(tick(100, 6, high: 100), source: .tencent, now: now))
        XCTAssertFalse(gate.approve(tick(100, 2, high: 115), source: .tencent, now: now))
        XCTAssertFalse(gate.approve(tick(100, 1, high: 110), source: .sina, now: now))
        XCTAssertTrue(gate.approve(tick(100, high: 100), source: .sina, now: now))
    }

    func testRouterCorroboratesOnlyWhenNecessaryAndReportsRejection() async throws {
        for other in [100, 102] {
            let first = TestMainlandFeed(.tencent, [tick(100, 4), tick(102)])
            let second = TestMainlandFeed(.sina, [tick(Decimal(other))])
            let provider = router(first, second)
            let normal = try await provider.fetch([mainland])
            XCTAssertEqual(normal[mainland]?.source, .tencent)
            let checked = try await provider.fetch([mainland])
            XCTAssertEqual(checked[mainland]?.price, Decimal(other))
            XCTAssertEqual(checked[mainland]?.source, .sina)
            let count = await second.requests
            XCTAssertEqual(count, 1)
            let health = await provider.health[.a]
            XCTAssertEqual(health?[.tencent]?.rejected, 1)
        }
    }

    func testDisabledSourceNeverQueriedAndPendingTickIsNotPublished() async throws {
        let second = TestMainlandFeed(.sina, [tick(110)])
        let provider = router(TestMainlandFeed(.tencent, [tick(110, 5), tick(110)]), second, enabled: false)
        do {
            _ = try await provider.fetch([mainland])
            XCTFail("Unconfirmed jump published")
        } catch ProviderError.empty {}
        let confirmed = try await provider.fetch([mainland])
        XCTAssertEqual(confirmed[mainland]?.price, 110)
        let count = await second.requests
        XCTAssertEqual(count, 0)
    }

    func testBeforeOpeningTimestampCannotTriggerLiveQuote() async throws {
        let open = QuoteClock.compact("20260605093001", market: .a)!
        let prior = quote(mainland, price: 100, previous: 100, at: open.addingTimeInterval(-2))
        let valid = quote(mainland, price: 100, previous: 100, at: open)
        let provider = router(TestMainlandFeed(.tencent, [prior]), TestMainlandFeed(.sina, [valid]), date: open)
        let result = try await provider.fetch([mainland])
        XCTAssertEqual(result[mainland]?.source, .sina)
    }

    func testStalePrimaryResumesAfterBackupFailsWhileRateLimitStillHolds() async throws {
        let primary = TestMainlandFeed(.tencent, [tick(99, 60), tick(99, 60), tick(99, 60), tick(100)])
        let backup = TestMainlandFeed(.sina, [tick(100, 2)])
        let provider = router(primary, backup)
        for _ in 0..<3 { _ = try await provider.fetch([mainland]) }
        await backup.failNext()
        // No missing cycle between a failing backup and a recovered primary.
        let recovered = try await provider.fetch([mainland])
        XCTAssertEqual(recovered[mainland]?.source, .tencent)
        let state = await provider.health[.a]
        XCTAssertNil(state?[.tencent]?.retryAfter)
        XCTAssertEqual(state?[.sina]?.retryAfter, now.addingTimeInterval(120))
    }

    func testStaleBackoffRequiresWorkingAlternativeAndRateLimitsAreRespected() async throws {
        for enabled in [true, false] {
            let first = TestMainlandFeed(.tencent, [tick(99, 60)])
            let provider = router(first, TestMainlandFeed(.sina, [tick(100)]), enabled: enabled)
            for _ in 0..<4 {
                let result = try await provider.fetch([mainland])
                XCTAssertEqual(result[mainland]?.price, enabled ? 100 : 99)
            }
            let count = await first.requests
            XCTAssertEqual(count, enabled ? 3 : 4)
            let health = await provider.health[.a]?[.tencent]
            XCTAssertEqual(health?.retryAfter, enabled ? now.addingTimeInterval(8) : nil)
        }
        let limited = TestMainlandFeed(.tencent, [])
        let provider = router(limited, TestMainlandFeed(.sina, [tick(100)]))
        _ = try await provider.fetch([mainland])
        _ = try await provider.fetch([mainland])
        let requests = await limited.requests
        let health = await provider.health[.a]?[.tencent]
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(health?.retryAfter, now.addingTimeInterval(120))
    }
}
