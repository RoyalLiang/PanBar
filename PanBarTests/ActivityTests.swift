import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class ActivityTests: XCTestCase {
    private let clock = MarketClock()
    private let now = ISO8601DateFormatter().date(from: "2026-06-01T02:00:00Z")!
    private func snap(_ price: Decimal, after seconds: TimeInterval, cached: Bool = false) -> PortfolioSnapshot {
        let at = now.addingTimeInterval(seconds)
        let holding = Holding(symbol: mainland, name: "A", quantity: 100, costPrice: 93)
        let input = PortfolioInputs(holdings: [holding], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let q = [mainland: quote(mainland, price: price, previous: 100, at: at)]
        return PortfolioService.assemble(input, updates: cached ? [:] : q, cached: q, converter: .empty, now: at)
    }
    func testCumulativeMoveAndGap() {
        var recorder = ActivityRecorder()
        XCTAssertTrue(recorder.observe(snap(100, after: 0), clock: clock).isEmpty)
        XCTAssertTrue(recorder.observe(snap(100.8, after: 10), clock: clock).isEmpty)
        let moved = recorder.observe(snap(101, after: 20), clock: clock)
        XCTAssertEqual(moved.first?.movePercent, 1)
        XCTAssertTrue(recorder.observe(snap(103, after: 25, cached: true), clock: clock).isEmpty)
        XCTAssertEqual(recorder.observe(snap(120, after: 350), clock: clock).map(\.kind), [.gap])
    }
    func testCloseReplacesSameSession() {
        var recorder = ActivityRecorder()
        let initial = recorder.observe(snap(102, after: 18120), clock: clock)
        XCTAssertEqual(initial.first?.kind, .close)
        XCTAssertEqual(initial.first?.price, 200)
        XCTAssertTrue(recorder.observe(snap(102, after: 18125), clock: clock).isEmpty)
        let updated = recorder.observe(snap(102.5, after: 18130), clock: clock)
        XCTAssertEqual(updated.first?.id, initial.first?.id)
    }
    func testScopeChangeClearsAnchor() {
        var recorder = ActivityRecorder()
        _ = recorder.observe(snap(100, after: 0), clock: clock)
        var other = snap(150, after: 10)
        other.portfolioID = UUID()
        XCTAssertTrue(recorder.observe(other, clock: clock).isEmpty)
    }
}
