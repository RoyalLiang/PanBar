import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class PeriodReviewTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-06-12T21:00:00Z")!
    private let selection = ReviewSelection(market: .us, benchmark: "SPX", length: 5)
    private let scope = UUID()

    private func sample(_ day: Int, _ amount: Decimal, _ index: Double? = 0) -> SessionReturn {
        SessionReturn(portfolioID: scope, market: .us, day: String(format: "2026-06-%02d", day),
                      profit: amount, capital: 100, benchmarks: index.map { ["SPX":$0] } ?? [:])
    }

    private var sessions: [SessionReturn] {
        [sample(1, -5), sample(2, 0), sample(3, 0), sample(4, 0), sample(5, 0),
         sample(8, 10, 0.02), sample(9, -20), sample(10, 0), sample(11, 0), sample(12, 0)]
    }

    func testDisjointRecordedWindows() throws {
        let report = PeriodReview(sessions.reversed(), scope: scope, selection: selection, asOf: now)
        let current = report.current
        let prior = try XCTUnwrap(report.previous)
        XCTAssertEqual(current.rows.map(\.day), Array(sessions.suffix(5)).map(\.day))
        XCTAssertEqual(prior.rows.map(\.day), Array(sessions.prefix(5)).map(\.day))
        XCTAssertEqual(try XCTUnwrap(current.gain), -0.12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(prior.gain), -0.05, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(current.excess), -0.14, accuracy: 1e-9)
        XCTAssertEqual(current.curve.maxDrawdown, 0.2, accuracy: 1e-9)
        XCTAssertEqual(current.positive, 1)
        XCTAssertEqual(current.negative, 1)
        XCTAssertEqual(current.best?.day, "2026-06-08")
        XCTAssertEqual(current.worst?.day, "2026-06-09")
    }

    func testRecoveryIsSeparateFromAnUnrelatedLaterDip() throws {
        let rows = [sample(1, 10),sample(2, -20),sample(3, 25),sample(4, 1),sample(5, -10)]
        let report = PeriodReview(rows, scope: scope, selection: selection, asOf: now)
        let loss = try XCTUnwrap(report.current.drawdown)
        XCTAssertEqual(loss.peak, "2026-06-01")
        XCTAssertEqual(loss.trough, "2026-06-02")
        XCTAssertEqual(loss.recovery, "2026-06-03")
        XCTAssertEqual(loss.atEnd, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(loss.gainToPeak), 1.0 / 9, accuracy: 1e-9)
    }

    func testOpeningLossAndTotalLoss() throws {
        let open = try XCTUnwrap(PeriodReview([sample(1, -20)], scope: scope, selection: selection, asOf: now)
            .current.drawdown)
        XCTAssertNil(open.peak)
        XCTAssertNil(open.recovery)
        XCTAssertEqual(try XCTUnwrap(open.gainToPeak), 0.25, accuracy: 1e-9)
        let loss = try XCTUnwrap(PeriodReview([sample(1, -100)], scope: scope, selection: selection, asOf: now)
            .current.drawdown)
        XCTAssertEqual(loss.atEnd, 1)
        XCTAssertNil(loss.gainToPeak)
        XCTAssertNil(PeriodReview([sample(1, 0), sample(2, 9)], scope: scope, selection: selection, asOf: now)
            .current.drawdown)
    }

    func testPartialAndMissingIndexNeverPretendToBeZero() {
        let incomplete = [sample(8, 10),sample(9, -20, nil)]
        let report = PeriodReview(incomplete, scope: scope, selection: selection, asOf: now)
        XCTAssertEqual(report.current.curve.matchedSessions, 1)
        XCTAssertNil(report.current.excess)
        XCTAssertNil(report.previous)
        XCTAssertEqual(report.available, 2)
        XCTAssertEqual(report.required, 10)
        XCTAssertNil(PeriodReview(Array(sessions.dropFirst()), scope: scope, selection: selection, asOf: now).previous)
    }

    func testPortfolioMarketAndAsOfFilter() {
        let otherScope = SessionReturn(portfolioID: nil, market: .us, day: "2026-06-10",
                                       profit: 98, capital: 100, benchmarks: [:])
        let otherMarket = SessionReturn(portfolioID: scope, market: .a, day: "2026-06-11",
                                        profit: 99, capital: 100, benchmarks: [:])
        let rows = [sample(10, 5), otherScope, otherMarket, sample(15, -50), sample(11, -101)]
        let report = PeriodReview(rows, scope: scope, selection: selection, asOf: now)
        XCTAssertEqual(report.current.rows, [rows[0]])
        XCTAssertNil(report.previous)
    }

    func testAIReceivesPercentagesAndCoverageOnly() {
        let snapshot = PortfolioSnapshot(baseCurrency: .usd, totalAssets: 0, totalCost: 0,
                                         todayPnL: 0, todayPnLPct: 0, allTimePnL: 0, allTimePnLPct: 0,
                                         positions: [], allQuotes: [:], asOf: now, portfolioID: scope)
        let analysis = InsightRequest(snapshot: snapshot, topic: .period, chinese: true, sessions: sessions, period: selection)
        XCTAssertEqual(analysis.localRange, "2026-06-08 – 2026-06-12")
        XCTAssertTrue(analysis.prompt.contains("尚未修复"))
        for part in ["-12.00%", "-14.00 个百分点", "-7.00 个百分点", "+15.00 个百分点"] {
            XCTAssertTrue(analysis.prompt.contains(part), part)
        }
        for part in [scope.uuidString, "2026-06", "SPX"] { XCTAssertFalse(analysis.prompt.contains(part)) }
        let short = InsightRequest(snapshot: snapshot, topic: .period, chinese: true,
                                   sessions: [sample(10, 1, nil)], period: selection)
        XCTAssertTrue(short.prompt.contains("无法与前期比较"))
        XCTAssertTrue(short.prompt.contains("无法比较完整期间"))
        XCTAssertFalse(short.prompt.contains("百分点"))
    }
}
