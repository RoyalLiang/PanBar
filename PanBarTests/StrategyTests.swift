import XCTest

#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

struct DeskFixture {
    let f = ResearchFixture()
    let other = SymbolID(code: "300750", market: .a)
    func plan() -> ResearchBook {
        var book = ResearchBook(scope: Portfolio.defaultID, symbol: other)
        book.automatic = true
        let days = Array(f.grid.days.suffix(64))
        for (i, date) in days.enumerated() {
            let level: Double
            switch i {
            case 32: level = 106
            case 33...37: level = 108
            case 40: level = 90
            case 41...50: level = 89
            case 58: level = 110
            case 59...62: level = 96
            case 63: level = 86
            default: level = 100
            }
            book.rows.append(
                PriceBar(
                    day: date, open: level, high: level + 1, low: level - 1, close: level,
                    volume: [32, 58].contains(i) ? 200 : 100))
        }
        book.rebuild(calendar: f.grid, sessions: [])
        return book
    }
    func pair() throws -> [ResearchBook] {
        var first = try f.sample()
        first.automatic = true
        return [first, plan()]
    }
    func snapshot() -> PortfolioSnapshot {
        let at = QuoteClock.compact("20260618150000", market: .a)!
        let holdings = [
            Holding(symbol: f.symbol, name: "A", quantity: 100, costPrice: 45),
            Holding(symbol: other, name: "B", quantity: 50, costPrice: 95),
        ]
        let input = PortfolioInputs(holdings: holdings, watchlist: [], alertSymbols: [], baseCurrency: .cny)
        return PortfolioService.assemble(
            input,
            updates: [
                f.symbol: quote(f.symbol, price: 50.75, previous: 49.5, at: at),
                other: quote(other, price: 86, previous: 96, at: at),
            ], cached: [:], converter: CurrencyConverter(fromCache: [:]), now: f.now, openMarkets: [])
    }
}

final class StrategyTests: XCTestCase {
    let fixture = DeskFixture()
    func testSessionWindowsUseOnlyAvailableClosesAndKeepFirstInvalidation() throws {
        let b = fixture.plan()
        let list = SignalObservation.history(b, calendar: fixture.f.grid)
        let first = try XCTUnwrap(list.first { $0.day == b.rows[32].day && !$0.weekly })
        XCTAssertTrue(first.entry)
        XCTAssertEqual(first.boundary, 101)
        XCTAssertEqual(first.invalidated, b.rows[38].day)
        XCTAssertEqual(first.outcomes[0], .measured(108.0 / 106 - 1))
        XCTAssertEqual(first.outcomes[1], .measured(108.0 / 106 - 1))
        XCTAssertEqual(first.outcomes[2], .measured(100.0 / 106 - 1))
        let last = try XCTUnwrap(list.first { $0.day == b.rows[63].day && !$0.weekly })
        XCTAssertFalse(last.entry)
        XCTAssertEqual(last.outcomes, [.waiting, .waiting, .waiting])
        let selling = try XCTUnwrap(list.first { $0.day == b.rows[40].day && !$0.weekly })
        let score = SignalObservation.score([first, last, selling], horizon: 5)
        XCTAssertEqual(score.samples, 2)
        XCTAssertEqual(score.hits, 2)
        XCTAssertGreaterThan(try XCTUnwrap(score.average), 0)
        var missing = b
        missing.rows.remove(at: 34)
        let after = SignalObservation.history(missing, calendar: fixture.f.grid)
        let broken = try XCTUnwrap(after.first { $0.day == first.day && !$0.weekly })
        XCTAssertEqual(broken.outcomes, [first.outcomes[0], .missing, .missing])
        XCTAssertNil(broken.invalidated)
        XCTAssertEqual(SignalObservation.score([broken, last], horizon: 5).samples, 0)
    }

    func testPortfolioWeightsAreLocalAndSuppressedWhenEstimated() throws {
        let plans = try fixture.pair()
        let facts = plans.compactMap { CloseAssessment($0, calendar: fixture.f.grid) }
        let basket = try XCTUnwrap(ResearchBasket(facts, threshold: 8))
        XCTAssertEqual(basket.risks, [fixture.other])
        var snap = fixture.snapshot()
        let summary = PortfolioCoverage(snapshot: snap, assessments: facts, tolerance: 8)
        XCTAssertTrue(summary.uncovered.isEmpty)
        XCTAssertEqual(try XCTUnwrap(summary.exposure), 4300.0 / 9375, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.stress), -4300.0 / 9375 * 0.08, accuracy: 1e-9)
        snap.staleFX = true
        XCTAssertNil(PortfolioCoverage(snapshot: snap, assessments: facts, tolerance: 8).stress)
    }
}
