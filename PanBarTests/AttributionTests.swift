import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class AttributionTests: XCTestCase {
    private let at = ISO8601DateFormatter().date(from: "2026-06-01T02:45:00Z")!
    private let position = Holding(symbol: mainland, name: "CN", quantity: 100, costPrice: 110)
    private func entry(_ kind: Trade.Kind, _ units: Decimal, _ price: Decimal, _ fee: Decimal = 0) -> Trade {
        Trade(date: at, account: position.account, holdingID: position.id, symbol: mainland,
              kind: kind, quantity: units, price: price, fee: fee)
    }
    private func evaluate(_ units: Decimal, entries: [Trade], price: Decimal = 105) -> DayAttribution {
        var h = position
        h.quantity = units
        let input = PortfolioInputs(holdings: units == 0 ? [] : [h], watchlist: [],
                                    alertSymbols: [], baseCurrency: .cny, trades: entries)
        return PortfolioService.assemble(input, updates: [mainland: quote(mainland, price: price, previous: 100, at: at)],
                                         cached: [:], converter: .empty, now: at).attribution
    }

    func testOvernightAndNewLot() {
        XCTAssertEqual(evaluate(100, entries: []).total, 500)
        XCTAssertEqual(evaluate(100, entries: [entry(.buy, 100, 110)]).total, -500)
    }

    func testPartialSaleAndCash() {
        let day = evaluate(60, entries: [entry(.sell, 40, 110, 2), entry(.dividend, 1, 25, 1)])
        XCTAssertEqual(day.total, 722)
        XCTAssertEqual(day.capital, 10_000)
        XCTAssertEqual(day.rows.first?.fees, 3)
    }

    func testFullExitAndRoundTrip() {
        XCTAssertEqual(evaluate(0, entries: [entry(.sell, 100, 103, 5)]).total, 295)
        XCTAssertEqual(evaluate(0, entries: [entry(.buy, 100, 102, 2),entry(.sell, 100, 103, 5)]).total, 93)
    }

    func testSplitNeedsRawClose() {
        var split = entry(.split, 2, 0)
        XCTAssertNil(evaluate(200, entries: [split], price: 52).total)
        split.splitPreviousClose = 100
        XCTAssertEqual(evaluate(200, entries: [split], price: 52).total, 400)
    }

    func testManualMismatchBlocksTotal() {
        var trade = entry(.buy, 30, 101)
        trade.quantityBefore = 60
        XCTAssertEqual(evaluate(100, entries: [trade]).gaps[mainland], .history)
    }

    func testPreOpenAndLunch() {
        let clock = MarketClock()
        XCTAssertEqual(clock.sessionDay(.us, at: at), "2026-05-29")
        XCTAssertEqual(clock.sessionDay(.a, at: at.addingTimeInterval(3600)), "2026-06-01")
    }
}
