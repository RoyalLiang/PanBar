import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class PerformanceTests: XCTestCase {
    func session(_ day: Int, _ pnl: Decimal, benchmark: Double? = 0.01) -> SessionReturn {
        SessionReturn(portfolioID: nil, market: .a, day: "2026-06-0\(day)", profit: pnl, capital: 100,
                      benchmarks: benchmark.map { ["SH000300": $0] } ?? [:])
    }

    func testLinkedAndDrawdown() throws {
        let curve = PerformanceCurve([session(3, 5), session(1, 10), session(2, -20)], benchmark: "SH000300")
        let last = try XCTUnwrap(curve.points.last)
        XCTAssertEqual(last.cumulative, -0.076, accuracy: 0.00001)
        XCTAssertEqual(curve.maxDrawdown, 0.2, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(last.benchmark), 0.030301, accuracy: 0.000001)
    }

    func testFirstDayLossAndMissingBenchmark() {
        let curve = PerformanceCurve([session(1, -40), session(3, 10, benchmark: nil)], benchmark: "SH000300")
        XCTAssertEqual(curve.matchedSessions, 1)
        XCTAssertEqual(curve.maxDrawdown, 0.4, accuracy: 0.00001)
        XCTAssertTrue(curve.points.allSatisfy { $0.benchmark == nil })
    }

    func testIndustryShareNeedsCompleteValuation() {
        let a = Holding(symbol: apple, name: "a", quantity: 3, costPrice: 100, industry: "IT")
        let b = Holding(symbol: microsoft, name: "b", quantity: 1, costPrice: 100)
        var snap = PortfolioService.computeSnapshotSync(holdings: [a,b], quotes: [apple:quote(apple),microsoft:quote(microsoft)],
                                                        converter: .empty, baseCurrency: .usd)
        XCTAssertEqual(IndustryShare.distribution(snap).first?.weight, 0.75)
        snap.cachedSymbols = [apple]
        XCTAssertTrue(IndustryShare.distribution(snap).isEmpty)
    }

    func testOnlyMatchedCloseEntersComparison() throws {
        let day = ISO8601DateFormatter().date(from: "2026-06-01T07:04:00Z")!
        let inputs = PortfolioInputs(holdings: [Holding(symbol: mainland, name: "", quantity: 100, costPrice: 90)],
                                     watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let price = quote(mainland, price: 105, previous: 100, at: day.addingTimeInterval(-240))
        let snapshot = PortfolioService.assemble(inputs, updates: [mainland: price], cached: [:], converter: .empty, now: day)
        var index = IndexQuote(descriptor: IndexCatalog.all[0], price: 102, prevClose: 100, change: 2, changePct: 0.02)
        func observation() throws -> SessionReturn {
            try XCTUnwrap(SessionReturn.observations(snapshot, indices: [index], clock: MarketClock()).first)
        }
        XCTAssertTrue(try observation().benchmarks.isEmpty)
        index.quotedAt = price.timestamp
        XCTAssertEqual(try observation().benchmarks[index.id], 0.02)
        index.isCached = true
        XCTAssertTrue(try observation().benchmarks.isEmpty)
    }
}
