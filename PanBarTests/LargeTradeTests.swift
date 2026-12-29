import XCTest

#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class LargeTradeTests: XCTestCase {
    private let now = QuoteClock.compact("20260605100500", market: .a)!
    private let clock = MarketClock()
    private let both = LargeTradePolicy(buys: true, sells: true)
    private func tick(_ symbol: SymbolID, _ at: Date) -> Quote {
        Quote(
            symbol: symbol, name: "Fixture", price: 100, prevClose: 99, open: 100, high: 101, low: 98, volume: nil,
            currency: .cny, timestamp: at, isClosed: false)
    }
    private func sample() throws -> IntradayTape {
        let raw = """
            [{"symbol":"sh600519","ticktime":"10:04:58","price":100,"volume":10000,"kind":"U"},
             {"symbol":"sh600519","ticktime":"10:04:58","price":100,"volume":9999,"kind":"U"},
             {"symbol":"sh600519","ticktime":"10:04:59","price":100,"volume":11000,"kind":"D"},
             {"symbol":"sh600519","ticktime":"10:04:59","price":100,"volume":19000,"kind":"D"},
             {"symbol":"sh600519","ticktime":"10:05:00","price":100,"volume":50000,"kind":"E"},
             {"symbol":"sh600519","ticktime":"10:05:00","price":100,"volume":60000}]
            """
        return try IntradayTape.decode(Data(raw.utf8), source: .sina, quote: tick(mainland, now), now: now)
    }
    func testSourceLabelsStaySeparateFromHistoricalSideAndUnknownIsSkipped() throws {
        let tape = try sample()
        var ledger = LargeTradeLedger()
        XCTAssertEqual(tape.rows.filter { $0.label == .unknown }.count, 2)
        let items = ledger.observe(tape, policy: both, scope: nil, now: now, clock: clock)
        XCTAssertEqual(items.map(\.kind), ["largeSell", "largeBuy"])
        XCTAssertEqual(items.map(\.amount), [1_900_000, 1_000_000])
        XCTAssertEqual(items.map(\.time), ["10:04:59", "10:04:58"])
        XCTAssertNotEqual(items[0].id, items[1].id)
    }

    func testOnlySelectedDirectionAndMinimumAmountCanNotify() throws {
        let tape = try sample()
        for policy in [
            LargeTradePolicy(), LargeTradePolicy(buys: true), LargeTradePolicy(sells: true),
            LargeTradePolicy(buys: true, sells: true, minimum: 191),
        ] {
            var ledger = LargeTradeLedger()
            let items = ledger.observe(tape, policy: policy, scope: nil, now: now, clock: clock)
            XCTAssertEqual(items.count, policy.enabled && policy.minimum < 191 ? 1 : 0)
            XCTAssertTrue(items.allSatisfy { policy.accepts($0.side) })
        }
        var settings = WatchSettings()
        settings.monitoring = true
        settings.risk = false
        settings.signals = false
        XCTAssertFalse(settings.valid)
        settings.largeTrades.buys = true
        XCTAssertTrue(settings.valid)
        settings.largeTrades.minimum = 0
        XCTAssertFalse(settings.valid)
        settings.largeTrades.minimum = 99
        settings.largeTrades.cooldown = 0
        XCTAssertFalse(settings.valid)
    }

    func testRejectsOldRowsInsideNewPageAndOtherVendors() throws {
        let rows: [IntradayTape.Row] = [
            .init(time: "10:04:29", price: 100, quantity: 100000, label: .buy),
            .init(time: "10:05:00", price: 100, quantity: 9999, label: .sell),
            .init(time: "10:05:00", price: 100, quantity: 9999, label: .sell),
        ]
        var ledger = LargeTradeLedger()
        let stale = IntradayTape(source: .sina, symbol: mainland, rows: rows, latest: now)
        XCTAssertTrue(ledger.observe(stale, policy: both, scope: nil, now: now, clock: clock).isEmpty)
        let tape = try sample()
        let wrong = IntradayTape(source: .eastmoney, symbol: mainland, rows: tape.rows, latest: now)
        XCTAssertTrue(ledger.observe(wrong, policy: both, scope: nil, now: now, clock: clock).isEmpty)
        XCTAssertTrue(
            ledger.observe(tape, policy: both, scope: nil, now: now.addingTimeInterval(31), clock: clock).isEmpty)
    }

    func testCooldownSurvivesRestartAndIsIndependentOfPortfolio() throws {
        let tape = try sample()
        var ledger = LargeTradeLedger()
        XCTAssertEqual(ledger.observe(tape, policy: both, scope: nil, now: now, clock: clock).count, 2)
        var restored = try JSONDecoder().decode(LargeTradeLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertTrue(restored.observe(tape, policy: both, scope: nil, now: now, clock: clock).isEmpty)
        XCTAssertEqual(
            restored.observe(tape, policy: both, scope: Portfolio.defaultID, now: now, clock: clock).count, 2)
        for (offset, expected) in [(297, 0), (298, 1)] {
            let later = now.addingTimeInterval(TimeInterval(offset))
            let row = IntradayTape.Row(
                time: offset == 297 ? "10:09:57" : "10:09:58", price: 100, quantity: 11111, label: .buy)
            let again = IntradayTape(source: .sina, symbol: mainland, rows: [row], latest: later)
            XCTAssertEqual(
                restored.observe(again, policy: both, scope: nil, now: later, clock: clock).count, expected)
        }
    }

    func testRotationAvoidsBurstAndRefusesStaleOrDisabledRequests() {
        var picker = LargeTradeRotation()
        let other = SymbolID(code: "300750", market: .a)
        let ticks = [mainland: tick(mainland, now), other: tick(other, now)]
        XCTAssertNil(picker.pick(ticks, policy: LargeTradePolicy(), now: now, clock: clock))
        XCTAssertEqual(picker.pick(ticks, policy: both, now: now, clock: clock)?.symbol, other)
        XCTAssertNil(picker.pick(ticks, policy: both, now: now.addingTimeInterval(4), clock: clock))
        XCTAssertEqual(
            picker.pick(ticks, policy: both, now: now.addingTimeInterval(5), clock: clock)?.symbol, mainland)
        XCTAssertNil(picker.pick(ticks, policy: both, now: now.addingTimeInterval(11), clock: clock))
        XCTAssertEqual(picker.pick(ticks, policy: both, now: now.addingTimeInterval(15), clock: clock)?.symbol, other)
        picker.pause(FeedIssue.limited, now: now.addingTimeInterval(16))
        let early = now.addingTimeInterval(310)
        XCTAssertNil(picker.pick([mainland: tick(mainland, early)], policy: both, now: early, clock: clock))
        XCTAssertNil(picker.pick(ticks, policy: both, now: now.addingTimeInterval(317), clock: clock))
        XCTAssertNotNil(
            picker.pick(
                [mainland: tick(mainland, early)], policy: both, now: now.addingTimeInterval(317), clock: clock))
    }

    #if SWIFT_PACKAGE
    func testExportOnlyEnablesRequestedLabelsAndSendsNoAmounts() throws {
        var settings = WatchSettings()
        settings.monitoring = true
        settings.largeTrades.sells = true
        let pref = ProviderPreference(order: [.tencent], enabled: [.tencent: true])
        let plan = RelayPlan(symbols: [mainland], settings: settings, preferences: [.a: pref])
        XCTAssertTrue(plan.valid)
        XCTAssertEqual(plan.settings.largeTrades, settings.largeTrades)
        var state = RelayState()
        let tape = try sample()
        state.collect(tape, plan: plan, at: now, clock: clock)
        XCTAssertEqual(state.queue.map(\.type), ["largeSell"])
        let raw = try JSONEncoder().encode(state)
        let json = String(decoding: raw, as: UTF8.self)
        for key in ["1900000", "quantity", "price", "amount"] { XCTAssertFalse(json.contains(key)) }
        var restored = try JSONDecoder().decode(RelayState.self, from: raw)
        restored.collect(tape, plan: plan, at: now, clock: clock)
        XCTAssertEqual(restored.queue.count, 1)
        var disabled = restored
        settings.largeTrades.sells = false
        let updated = RelayPlan(symbols: [mainland], settings: settings, preferences: [.a: pref])
        disabled.expire(plan: updated, at: now, clock: clock)
        XCTAssertTrue(disabled.queue.isEmpty)
        restored.expire(plan: plan, at: now.addingTimeInterval(31), clock: clock)
        XCTAssertTrue(restored.queue.isEmpty)
    }
    #endif
}
