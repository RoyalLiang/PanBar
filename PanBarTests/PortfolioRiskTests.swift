import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif
#if canImport(GRDB)
import GRDB
#endif

final class PortfolioRiskTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-06-05T21:00:00Z")!
    let clock = MarketClock()

    private func snap(_ weight: Int, _ seconds: TimeInterval = 0, industry: String? = "Other") -> PortfolioSnapshot {
        let date = now.addingTimeInterval(seconds)
        let holdings = [
            Holding(symbol: apple, name: "A", quantity: 10, costPrice: 95, industry: "Tech"),
            Holding(symbol: apple, name: "A2", quantity: Decimal(weight - 10), costPrice: 95, industry: "Tech"),
            Holding(symbol: microsoft, name: "B", quantity: Decimal(100 - weight), costPrice: 90, industry: industry)
        ]
        return PortfolioService.computeSnapshotSync(holdings: holdings,
            quotes: [apple: quote(apple, at: date), microsoft: quote(microsoft, at: date)],
            converter: .empty, baseCurrency: .usd, now: date)
    }

    private func book(_ metrics: Set<RiskMetric> = [.security]) -> RiskBook {
        var book = RiskBook(scope: nil)
        var policy = RiskPolicy()
        policy.enabled = metrics
        policy.cooldownMinutes = 15
        policy.security = 60
        policy.industry = 80
        policy.length = 5
        policy.market = .us
        book.configure(policy)
        return book
    }

    func testDisabledByDefaultAndDuplicateLotsCountOnce() {
        var fresh = RiskBook(scope: nil)
        XCTAssertTrue(fresh.evaluate(snap(80), sessions: [], clock: clock).changes.isEmpty)
        var active = book([.security, .industry])
        let result = active.evaluate(snap(60, industry: "Tech"), sessions: [], clock: clock)
        XCTAssertEqual(result.readings[.security]?.ratio, 0.6)
        XCTAssertEqual(result.readings[.industry]?.ratio, 1)
        XCTAssertEqual(result.changes.map(\.kind), [.breach, .breach])
        XCTAssertTrue(active.evaluate(snap(70, industry: "Tech"), sessions: [], clock: clock).changes.isEmpty)
    }

    func testUnknownNeverRearmsOrClearsBreach() {
        var active = book([.security,.industry])
        _ = active.evaluate(snap(70, industry: "Tech"), sessions: [], clock: clock)
        var cache = snap(50)
        cache.cachedSymbols = [apple]
        let invalid = active.evaluate(cache, sessions: [], clock: clock)
        XCTAssertEqual(invalid.readings[.security]?.missing, .prices)
        XCTAssertTrue(invalid.changes.isEmpty)
        cache.cachedSymbols = []
        cache.staleFX = true
        XCTAssertTrue(active.evaluate(cache, sessions: [], clock: clock).changes.isEmpty)
        let labels = active.evaluate(snap(70, industry: nil), sessions: [], clock: clock)
        XCTAssertEqual(labels.readings[.industry]?.missing, .industry)
        XCTAssertTrue(labels.changes.isEmpty)
        XCTAssertEqual(active.states[.industry]?.above, true)
    }

    func testCooldownPersistsAndRecoveryResets() throws {
        var active = book()
        func evaluate(_ amount: Int, _ seconds: TimeInterval) -> [RiskEvent] {
            active.evaluate(snap(amount, seconds), sessions: [], clock: clock).changes
        }
        XCTAssertEqual(evaluate(65,0).first?.kind, .breach)
        XCTAssertEqual(evaluate(50,10).first?.kind, .recovery)
        let suppressed = evaluate(65,30)
        XCTAssertEqual(suppressed.first?.kind, .suppressed)
        XCTAssertEqual(suppressed.first?.notify, false)
        active = try JSONDecoder().decode(RiskBook.self, from: JSONEncoder().encode(active))
        XCTAssertTrue(evaluate(75,899).isEmpty)
        XCTAssertEqual(evaluate(70,900).first?.notify, true)
        XCTAssertTrue(evaluate(70,9999).isEmpty)
        XCTAssertEqual(evaluate(50,10000).first?.notify, true)
    }

    func testCrossScopeAndUnrelatedEditsCannotRearm() {
        var active = book()
        var other = snap(80)
        other.portfolioID = UUID()
        XCTAssertTrue(active.evaluate(other, sessions: [], clock: clock).changes.isEmpty)
        _ = active.evaluate(snap(80), sessions: [], clock: clock)
        var policy = active.policy
        policy.industry = 39
        active.configure(policy)
        XCTAssertTrue(active.evaluate(snap(80), sessions: [], clock: clock).changes.isEmpty)
        policy.enabled = []
        active.configure(policy)
        XCTAssertTrue(active.states.isEmpty)
    }

    func testDrawdownRequiresConsecutiveClosesAndUsesEndingLoss() throws {
        func series(_ values: [Int]) -> [SessionReturn] {
            values.enumerated().map { i, value in
                SessionReturn(portfolioID: nil, market: .us, day: "2026-06-0\(i+1)",
                              profit: Decimal(value), capital: 100, benchmarks: [:])
            }
        }
        var active = book([.drawdown])
        let decline = series([10,-20,0,0,0])
        var incomplete = decline
        incomplete.remove(at: 2)
        incomplete.append(SessionReturn(portfolioID: nil, market: .us, day: "2026-05-29", profit: 0,
                                        capital: 100, benchmarks: [:]))
        let gap = active.evaluate(snap(50), sessions: incomplete, clock: clock)
        XCTAssertEqual(gap.readings[.drawdown]?.missing, .closes)
        XCTAssertTrue(gap.changes.isEmpty)
        let result = active.evaluate(snap(50), sessions: decline, clock: clock)
        XCTAssertEqual(try XCTUnwrap(result.changes.first?.ratio), 0.2, accuracy: 1e-9)
        XCTAssertEqual(result.changes.first?.kind, .breach)
        let recovery = active.evaluate(snap(50), sessions: series([10,-20,25,0,0]), clock: clock)
        XCTAssertEqual(recovery.changes.first?.kind, .recovery)
    }

    func testEventHistoryIsBounded() {
        var active = book()
        for i in 0..<130 {
            _ = active.evaluate(snap(i.isMultiple(of: 2) ? 70 : 50, Double(i) * 1000),
                                sessions: [], clock: clock)
        }
        XCTAssertEqual(active.events.count, 100)
        XCTAssertTrue(active.valid)
    }

    #if canImport(GRDB)
    func testStorePreservesEventsAcrossEditsRestartAndBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabasePool(path: dir.appendingPathComponent("test.sqlite").path)
        defer { try? db.close() }
        try Migrations.register(db)
        let repo = PortfolioRepository(dbPool: db)
        let start = try repo.configureRisk(book().policy, scope: nil, replacing: RiskPolicy())
        var next = start
        _ = next.evaluate(snap(75), sessions: [], clock: clock)
        try repo.persistRisk(next, replacing: start)
        XCTAssertThrowsError(try repo.persistRisk(next, replacing: start))
        var changed = start.policy
        changed.cooldownMinutes = 30
        let updated = try repo.configureRisk(changed, scope: nil, replacing: start.policy)
        XCTAssertEqual(updated.events, next.events)
        XCTAssertThrowsError(try repo.configureRisk(changed, scope: nil, replacing: start.policy))
        let store = BackupStore(dbPool: db)
        let data = try BackupCodec.encode(store.export(version: "1.3.0"))
        try store.restore(BackupCodec.decode(data), merge: false)
        var restored = try repo.riskBook(scope: nil)
        XCTAssertEqual(restored, updated)
        XCTAssertTrue(restored.evaluate(snap(75), sessions: [], clock: clock).changes.isEmpty)
        XCTAssertEqual(restored.evaluate(snap(55), sessions: [], clock: clock).changes.first?.kind, .recovery)
    }
    #endif
}
