import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

final class ClockTests: XCTestCase {
    let clock = MarketClock()
    func testShanghaiOpen() { XCTAssertEqual(clock.status(.a, at: instant("2026-06-01T01:30:00Z")), .open) }
    func testShanghaiLunch() { XCTAssertEqual(clock.status(.a, at: instant("2026-06-01T03:50:00Z")), .lunchBreak) }
    func testHKStillTrading() { XCTAssertEqual(clock.status(.hk, at: instant("2026-06-01T03:50:00Z")), .open) }
    func testWeekend() { XCTAssertFalse(clock.anyOpen(at: instant("2026-06-06T02:10:00Z"))) }
    func testUSInSummer() { XCTAssertEqual(clock.status(.us, at: instant("2026-06-01T13:45:00Z")), .open) }
    func testUSInWinter() { XCTAssertEqual(clock.status(.us, at: instant("2026-01-08T13:45:00Z")), .closed) }

    func testOverrideExpiresAtLocalMidnight() {
        struct Holiday: MarketOverrides {
            func overrideValue(_ market: Market) -> String? { "2026-06-01:closed" }
        }
        let overridden = MarketClock(settingsRepo: Holiday())
        XCTAssertEqual(overridden.status(.a, at: instant("2026-06-01T02:00:00Z")), .closed)
        XCTAssertEqual(overridden.status(.a, at: instant("2026-06-02T02:00:00Z")), .open)
    }
}

private final class Rules: AlertStore {
    var rule = Alert(symbol: apple, name: "A", condition: .priceAbove, threshold: 120)
    var records = 0
    var fail = false
    func active() throws -> [Alert] { [rule] }
    func record(_ alert: Alert, quote: Quote, at date: Date, evidence: AlertEvidence?) throws {
        if fail { throw ProviderError.empty }
        records += 1
    }
}

@MainActor private final class Notices: AlertNotifying {
    var count = 0
    func send(identifier: String, title: String, body: String, sound: Bool) { count += 1 }
}

final class AlertTests: XCTestCase {
    private let rules = Rules()
    private let now = instant("2026-06-05T19:00:00Z") // Friday in New York, Saturday in Shanghai

    @MainActor
    private func check(_ date: Date? = nil, age: TimeInterval = 0) throws -> Int {
        let time = date ?? now
        let engine = AlertEngine(alertsRepo: rules, notifier: Notices())
        return try engine.evaluate(quotes: [apple: quote(apple, at: time.addingTimeInterval(-age))], now: time).count
    }

    @MainActor private func checkPosition(_ condition: AlertCondition, _ threshold: Decimal,
                                          missingFX: Bool = false, include: Bool = true) throws -> Int {
        rules.rule.condition = condition
        rules.rule.threshold = threshold
        let engine = AlertEngine(alertsRepo: rules, notifier: Notices())
        let lots = [Holding(symbol: apple, name: "A", quantity: 2, costPrice: 100),
                    Holding(symbol: apple, name: "B", quantity: 1, costPrice: 88),
                    Holding(symbol: microsoft, name: "C", quantity: 3, costPrice: 100)]
        let data = [apple: quote(apple, at: now), microsoft: quote(microsoft, at: now)]
        let input = PortfolioInputs(holdings: include ? lots : [], watchlist: [], alertSymbols: [apple],
                                    baseCurrency: missingFX ? .cny : .usd)
        let snap = PortfolioService.assemble(input, updates: data, cached: [:], converter: .empty, now: now)
        return try engine.evaluate(quotes: data, snapshot: snap, now: now).count
    }

    @MainActor func testWeightedReturn() async throws {
        XCTAssertEqual(try checkPosition(.returnAbove, 0.25), 1)
        XCTAssertEqual(try checkPosition(.returnBelow, 0.23), 0)
    }

    @MainActor func testSumNativeProfitWithoutFX() async throws {
        XCTAssertEqual(try checkPosition(.pnlAbove, 72, missingFX: true), 1)
        XCTAssertEqual(try checkPosition(.pnlBelow, 71), 0)
    }

    @MainActor func testWeightRequiresCompleteValuation() async throws {
        XCTAssertEqual(try checkPosition(.weightAbove, 0.5), 1)
        XCTAssertEqual(try checkPosition(.weightAbove, 0.5, missingFX: true), 0)
        XCTAssertEqual(try checkPosition(.weightAbove, 0.51), 0)
    }

    @MainActor func testPositionMustBePresent() async throws {
        XCTAssertEqual(try checkPosition(.pnlAbove, 0, include: false), 0)
    }

    @MainActor func testUnknownTimestampDoesNotTrigger() async throws {
        let engine = AlertEngine(alertsRepo: rules, notifier: Notices())
        let time = Quote.unknownTime
        XCTAssertTrue(try engine.evaluate(quotes: [apple: quote(apple, at: time)], now: time).isEmpty)
    }

    @MainActor func testExactPrice() async throws { XCTAssertEqual(try check(), 1) }
    @MainActor func testStale() async throws { XCTAssertEqual(try check(age: 301), 0) }
    @MainActor func testFuture() async throws { XCTAssertEqual(try check(age: -600), 0) }
    @MainActor func testDisabled() async throws { rules.rule.isActive = false; XCTAssertEqual(try check(), 0) }

    @MainActor func testMarketSpecificHours() async throws {
        rules.rule.tradingHoursOnly = true
        XCTAssertEqual(try check(instant("2026-06-05T02:00:00Z")), 0)
        XCTAssertEqual(try check(), 1)
    }

    @MainActor func testWeekdayUsesLocalDate() async throws {
        rules.rule.weekdaysOnly = true
        XCTAssertEqual(try check(), 1)
        XCTAssertEqual(try check(now.addingTimeInterval(86400)), 0)
    }

    @MainActor func testDailyCap() async throws {
        rules.rule.lastTriggerDay = "2026-06-05"
        rules.rule.triggerCountToday = 1
        rules.rule.maxTriggersPerDay = 1
        XCTAssertEqual(try check(), 0)
        XCTAssertEqual(try check(now.addingTimeInterval(86400)), 1)
    }

    @MainActor func testCooldownBoundary() async throws {
        rules.rule.lastTriggeredAt = now
        XCTAssertEqual(try check(now.addingTimeInterval(299)), 0)
        XCTAssertEqual(try check(now.addingTimeInterval(300)), 1)
    }

    @MainActor func testAndOr() async throws {
        rules.rule.secondaryCondition = .changePctBelow
        rules.rule.secondaryThreshold = -0.1
        XCTAssertEqual(try check(), 0)
        rules.rule.conditionLogic = .or
        XCTAssertEqual(try check(), 1)
    }

    @MainActor func testExactPercent() async {
        let engine = AlertEngine(alertsRepo: rules, notifier: Notices())
        XCTAssertTrue(engine.match(cond: .changePctAbove, threshold: 0.03, quote: quote(apple, price: 103, previous: 100)))
        XCTAssertTrue(engine.match(cond: .changePctBelow, threshold: -0.03, quote: quote(apple, price: 97, previous: 100)))
    }

    @MainActor func testCrossingRearmsAfterFalling() async throws {
        let sink = Notices()
        let engine = AlertEngine(alertsRepo: rules, notifier: sink)
        rules.rule.crossingOnly = true
        for price: Decimal in [121, 119, 120, 130, 118, 124] {
            try engine.evaluate(quotes: [apple: quote(apple, price: price, at: now)], now: now)
        }
        XCTAssertEqual(sink.count, 2)
        XCTAssertEqual(rules.records, 2)
    }

    @MainActor func testFailedCommitDoesNotNotify() async {
        let sink = Notices()
        let engine = AlertEngine(alertsRepo: rules, notifier: sink)
        rules.fail = true
        XCTAssertThrowsError(try engine.evaluate(quotes: [apple: quote(apple, at: now)], now: now))
        XCTAssertEqual(sink.count, 0)
    }
}
