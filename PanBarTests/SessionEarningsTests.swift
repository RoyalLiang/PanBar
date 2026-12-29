import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class SessionEarningsTests: XCTestCase {
    private let clock = MarketClock()
    private let first = Holding(symbol: mainland, name: "A", quantity: 100, costPrice: 90)
    private let second = Holding(symbol: SymbolID(code: "000001", market: .a), name: "B", quantity: 200, costPrice: 60)
    private func time(_ stamp: String) -> Date { QuoteClock.compact(stamp, market: .a)! }
    private func mark(_ holding: Holding, at stamp: String, price: Decimal = 102) -> Quote {
        quote(holding.symbol, price: price, previous: 100, at: time(stamp))
    }
    private func snapshot(
        _ now: String, updates: [Quote] = [], cache: [Quote] = [], holdings: [Holding]? = nil,
        trades: [Trade] = [], adjustments: [PositionAdjustment] = [], currency: Currency = .cny
    ) -> PortfolioSnapshot {
        let input = PortfolioInputs(holdings: holdings ?? [first], watchlist: [], alertSymbols: [],
                                    baseCurrency: currency, trades: trades, adjustments: adjustments)
        return PortfolioService.assemble(input,
            updates: Dictionary(uniqueKeysWithValues: updates.map { ($0.symbol, $0) }),
            cached: Dictionary(uniqueKeysWithValues: cache.map { ($0.symbol, $0) }),
            converter: .empty, now: time(now), clock: clock)
    }

    func testLateMainlandStampSurvivesWeekendRestartAndPreopen() {
        let late = mark(first, at: "20260605163400")
        let fresh = snapshot("20260605170000", updates: [late])
        let restarted = snapshot("20260607100000", cache: [late])
        let preopen = snapshot("20260608091000", updates: [mark(first, at: "20260608090500")], cache: [late])
        for snap in [fresh, restarted, preopen] {
            let day = snap.attribution.display
            XCTAssertEqual(day.days, ["2026-06-05"])
            XCTAssertEqual(day.total, 200)
            XCTAssertEqual(day.rows.first?.quotedAt, late.timestamp)
            XCTAssertTrue(day.gaps.isEmpty)
            XCTAssertEqual(MenuWidget.session.read(snap), WidgetReading(widget: .session, amount: 200, estimated: true))
            XCTAssertNil(snap.attribution.total)
            XCTAssertNil(snap.attribution.capital)
            XCTAssertEqual(snap.attribution.gaps[mainland], .quote)
            XCTAssertTrue(SessionReturn.observations(snap, indices: [], clock: clock).isEmpty)
            var recorder = ActivityRecorder()
            XCTAssertTrue(recorder.observe(snap, clock: clock).isEmpty)
        }
        let next = snapshot("20260608093000", cache: [late])
        XCTAssertNil(MenuWidget.session.read(next).amount)
        XCTAssertFalse(MenuWidget.session.read(next).estimated)
    }

    func testIntradayPartialRefreshDelayLunchAndRecovery() {
        let current = mark(first, at: "20260605102500")
        let old = mark(second, at: "20260605102425", price: 98)
        let both = [first, second]
        let partial = snapshot("20260605102500", updates: [current], cache: [old], holdings: both)
        XCTAssertEqual(partial.attribution.display.rows.map(\.estimated), [true, false])
        XCTAssertNil(partial.attribution.total)
        XCTAssertEqual(partial.attribution.rows.map(\.id), [mainland])
        let delayed = snapshot("20260605102500", updates: [current, old], holdings: both)
        let lunch = snapshot("20260605120700", cache: [current, old], holdings: both)
        for snap in [partial, delayed, lunch] {
            XCTAssertEqual(MenuWidget.session.read(snap).amount, -200)
            XCTAssertTrue(MenuWidget.session.read(snap).estimated)
            XCTAssertEqual(snap.attribution.display.total, -200)
            var settings = WatchSettings()
            settings.details = true
            let reminder = WatchReminder(topic: .profit, date: snap.asOf)
            XCTAssertEqual(reminder.content(settings: settings, snapshot: snap, privateMode: false,
                now: snap.asOf, clock: clock), L("watch.incomplete"))
        }
        let recovered = snapshot("20260605102505", updates: [current, mark(second, at: "20260605102505", price: 99)],
                                 cache: Array(partial.allQuotes.values), holdings: both)
        XCTAssertEqual(MenuWidget.session.read(recovered).amount, 0)
        XCTAssertFalse(MenuWidget.session.read(recovered).estimated)
        XCTAssertEqual(recovered.attribution.total, 0)
    }

    func testMixedMarketsUseTheirOwnSessionsAndConvertOnce() throws {
        let us = Holding(symbol: apple, name: "US", quantity: 2, costPrice: 100)
        let input = PortfolioInputs(holdings: [first, us], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let fridayClose = try XCTUnwrap(QuoteClock.compact("20260605160000", market: .us))
        let snap = PortfolioService.assemble(input,
            updates: [mainland: mark(first, at: "20260608110000")],
            cached: [apple: quote(apple, price: 98, previous: 100, at: fridayClose)],
            converter: CurrencyConverter(usdcny: 7, hkdcny: nil), now: time("20260608110000"), clock: clock)
        XCTAssertEqual(snap.attribution.display.days, ["2026-06-05", "2026-06-08"])
        XCTAssertEqual(snap.attribution.display.total, 172)
        XCTAssertTrue(MenuWidget.session.read(snap).estimated)
        XCTAssertNil(snap.attribution.total)
    }

    func testEstimatesUseActualTradesEvenAfterExit() {
        let q = mark(first, at: "20260605150000")
        func trade(_ kind: Trade.Kind, _ qty: Decimal, _ price: Decimal, _ fee: Decimal) -> Trade {
            Trade(date: time("20260605110000"), account: first.account, holdingID: first.id,
                  symbol: mainland, kind: kind, quantity: qty, price: price, fee: fee)
        }
        let entries = [trade(.sell, 40, 110, 2), trade(.dividend, 1, 25, 1)]
        let snap = snapshot("20260605153000", cache: [q], trades: entries)
        XCTAssertEqual(snap.todayPnL, 200)
        XCTAssertEqual(snap.attribution.display.total, 622)
        XCTAssertEqual(snap.attribution.display.rows.first?.fees, 3)
        let exited = snapshot("20260605153000", cache: [q], holdings: [], trades: [trade(.sell, 100, 103, 5)])
        XCTAssertEqual(MenuWidget.session.read(exited).amount, 295)
        let split = snapshot("20260605153000", cache: [q], trades: [trade(.split, 2, 0, 0)])
        XCTAssertEqual(split.attribution.display.gaps[mainland], .split)
        XCTAssertNil(MenuWidget.session.read(split).amount)
    }

    func testNoPartialOrUnusableTotals() {
        let q = mark(first, at: "20260605102500")
        let edit = PositionAdjustment(id: first.id, account: first.account, symbol: mainland, date: q.timestamp, removed: false)
        for snap in [
            snapshot("20260605110000", cache: [q], holdings: [first, second]),
            snapshot("20260605110000", cache: [q], adjustments: [edit]),
            snapshot("20260605110000", cache: [q], currency: .usd),
            snapshot("20260605110000", cache: [quote(mainland, at: Quote.unknownTime)]),
            snapshot("20260605110000", cache: [mark(first, at: "20260605113000")]),
            snapshot("20260605110000", cache: [mark(first, at: "20260605092000")]),
            snapshot("20260605110000", cache: [quote(mainland, previous: 0, at: q.timestamp)]),
        ] {
            XCTAssertNil(snap.attribution.display.total)
            XCTAssertNil(MenuWidget.session.read(snap).amount)
        }
    }

    func testRegularCloseWinsAndUSAfterHoursIsExcluded() {
        let close = mark(first, at: "20260605150000")
        let late = mark(first, at: "20260605164500", price: 103)
        let result = snapshot("20260605180000", updates: [late], cache: [close])
        XCTAssertEqual(MenuWidget.session.read(result).amount, 200)
        XCTAssertTrue(MenuWidget.session.read(result).estimated)
        let confirmed = snapshot("20260605180000", updates: [close], cache: [late])
        XCTAssertEqual(confirmed.attribution.total, 200)
        XCTAssertFalse(MenuWidget.session.read(confirmed).estimated)
        XCTAssertEqual(SessionReturn.observations(confirmed, indices: [], clock: clock).first?.profit, 200)
        let us = Holding(symbol: apple, name: "US", quantity: 5, costPrice: 90)
        let outside = quote(apple, at: QuoteClock.compact("20260605180000", market: .us)!)
        let after = snapshot("20260606070000", updates: [outside], holdings: [us], currency: .usd)
        XCTAssertNil(MenuWidget.session.read(after).amount)
    }
}
