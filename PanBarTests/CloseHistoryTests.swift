import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif
#if canImport(GRDB)
import GRDB
#endif

private struct DayOverride: MarketOverrides {
    let value: String
    func overrideValue(_ market: Market) -> String? { value }
}

final class CloseHistoryTests: XCTestCase {
    private let clock = MarketClock()
    private let selection = ReviewSelection(market: .us, benchmark: "SPX", length: 5)
    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private var date: Date { at("2026-06-05T22:00:00Z") }

    func testLongHolidayAndLocalOverride() {
        let festival = at("2026-02-23T02:00:00Z")
        XCTAssertEqual(clock.status(.a, at: festival), .closed)
        XCTAssertEqual(clock.referenceClose(.a, at: festival), at("2026-02-13T07:00:00Z"))
        let manual = MarketClock(settingsRepo: DayOverride(value: "2026-02-23:open"))
        XCTAssertEqual(manual.status(.a, at: festival), .open)
        XCTAssertEqual(manual.status(.a, at: at("2026-02-22T02:00:00Z")), .closed)
        XCTAssertFalse(clock.exchangeDay(.a, at: at("2028-02-10T03:00:00Z")).verified)
        XCTAssertFalse(clock.exchangeDay(.us, at: at("2030-01-07T14:00:00Z")).verified)
    }

    func testMainland2027TradingYear() {
        let year = clock.completedDays(.a, through: at("2027-12-31T08:00:00Z"), count: 365)
        XCTAssertEqual(year.count, 365)
        XCTAssertTrue(year.allSatisfy { $0.verified && $0.id.hasPrefix("2027-") })
        XCTAssertEqual(year.filter { $0.trades }.count, 243)
        XCTAssertEqual(year.filter { $0.kind == .holiday }.map { $0.id }.sorted(), [
            "2027-01-01", "2027-02-05", "2027-02-08", "2027-02-09", "2027-02-10", "2027-02-11",
            "2027-02-12", "2027-04-05", "2027-05-03", "2027-05-04", "2027-05-05", "2027-06-09",
            "2027-09-15", "2027-10-01", "2027-10-04", "2027-10-05", "2027-10-06", "2027-10-07",
        ])
        for day in ["01-31", "02-14", "05-08", "09-26", "10-09"] {
            XCTAssertEqual(clock.exchangeDay(.a, at: at("2027-" + day + "T02:00:00Z")).kind, .weekend)
        }
        XCTAssertEqual(clock.referenceClose(.a, at: at("2027-02-14T03:00:00Z")), at("2027-02-04T07:00:00Z"))
        XCTAssertEqual(clock.status(.a, at: at("2027-02-15T02:00:00Z")), .open)
    }

    func testHalfDaysAndDaylightSaving() {
        XCTAssertEqual(clock.status(.hk, at: at("2026-12-24T04:01:00Z")), .closed)
        XCTAssertEqual(clock.referenceClose(.hk, at: at("2026-12-24T05:00:00Z")), at("2026-12-24T04:00:00Z"))
        XCTAssertEqual(clock.referenceClose(.us, at: at("2026-11-27T19:00:00Z")), at("2026-11-27T18:00:00Z"))
        XCTAssertEqual(clock.referenceClose(.us, at: at("2025-07-03T17:04:00Z")), at("2025-07-03T17:00:00Z"))
        XCTAssertEqual(clock.status(.us, at: at("2026-07-03T17:04:00Z")), .closed)
        XCTAssertEqual(clock.status(.a, at: at("2026-06-05T04:10:00Z")), .lunchBreak)
        XCTAssertTrue(clock.completedDays(.a, through: at("2026-06-05T04:10:00Z"), count: 1).isEmpty)
    }

    func testHolidaysDoNotCreateFalseMissingDays() {
        let days = clock.completedDays(.us, through: at("2026-07-06T22:00:00Z"), count: 5)
        let close = SessionReturn(portfolioID: nil, market: .us, day: "2026-07-06", profit: 1, capital: 10, benchmarks: [:])
        let report = CloseHistory(days: days, scope: nil, selection: selection, sessions: [close], checks: [])
        XCTAssertEqual(report.expected, 2)
        XCTAssertEqual(report.missing, 1)
        XCTAssertEqual(report.missingIndices, 1)
        XCTAssertEqual(report.rows.filter(\.missingClose).first?.id, "2026-07-02")
    }

    func testMissingFXStillAllowsNativeReturn() {
        let holding = Holding(symbol: apple, name: "A", quantity: 10, costPrice: 100)
        let inputs = PortfolioInputs(holdings: [holding], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let prices = [apple: quote(apple, at: clock.referenceClose(.us, at: date))]
        let snapshot = PortfolioService.assemble(inputs, updates: prices, cached: [:], converter: .empty, now: date)
        XCTAssertEqual(CloseCheck.observations(snapshot, clock: clock).first?.reasons, [.fx])
        XCTAssertEqual(SessionReturn.observations(snapshot, indices: [], clock: clock).first?.profit, 50)
        let offline = PortfolioService.assemble(inputs, updates: [:], cached: prices, converter: .empty, now: date)
        XCTAssertEqual(CloseCheck.observations(offline, clock: clock).first?.reasons, [.quote])
        XCTAssertTrue(SessionReturn.observations(offline, indices: [], clock: clock).isEmpty)
    }

    private func edit(_ amount: String, capital: String = "100", old: SessionReturn? = nil) throws -> CloseCorrection {
        try CloseCorrection(scope: nil, selection: selection, date: date, now: date, clock: clock, profit: amount,
                            capital: capital, benchmarkPercent: "1.25", expected: old)
    }

    func testCalendarDateAndRevisionIntegrity() throws {
        for invalid in ["0000-01-01", "2026-00-01", "2026-02-29", "2026-04-31", "2026/06/09",
                        "2026-11-00", "2026-10-2", "1900-02-29", "2026-01-01 "] {
            XCTAssertNil(StatementDay.ordinal(invalid), invalid)
        }
        XCTAssertEqual(try XCTUnwrap(StatementDay.ordinal("2000-03-01")) -
                       XCTUnwrap(StatementDay.ordinal("2000-02-28")), 2)
        var row = try edit("4").replacement
        XCTAssertTrue(row.valid)
        row.revisions = [SessionRevision(changedAt: Date(), priorProfit: 3, priorCapital: nil, priorBenchmarks: nil)]
        XCTAssertFalse(row.valid)
    }

    func testStatementValidation() throws {
        XCTAssertThrowsError(try edit("1", capital: "0"))
        XCTAssertThrowsError(try edit("-101"))
        XCTAssertThrowsError(try edit("123x"))
        for day in ["2026-06-06T22:00:00Z","2026-06-08T22:00:00Z","2026-01-01T20:00:00Z"] {
            XCTAssertThrowsError(try CloseCorrection(scope: nil, selection: selection, date: at(day), now: date, clock: clock,
                                                     profit: "2", capital: "100", benchmarkPercent: "", expected: nil))
        }
        let row = try edit("-5").replacement
        XCTAssertEqual(row.benchmarks["SPX"], 0.0125)
        XCTAssertThrowsError(try edit("-5", old: row))
    }

    #if canImport(GRDB)
    func testConcurrentCorrectionAndAutoRefreshPreserveProvenance() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try DatabasePool(path: folder.appendingPathComponent("history.sqlite").path)
        defer { try? db.close() }
        try Migrations.register(db)
        let repo = PortfolioRepository(dbPool: db)
        let first = try edit("10")
        try await repo.correctClose(first)
        do { try await repo.correctClose(first); XCTFail("Duplicate stale edit") } catch StoreError.changed {}
        try await repo.correctClose(edit("8", old: first.replacement))
        let updated = SessionReturn(portfolioID: nil, market: .us, day: "2026-06-05",
                                    profit: 180, capital: 900, benchmarks: ["SPX": 0.25, "NDX": 0.03])
        try await repo.recordSessions([updated])
        let backup = BackupStore(dbPool: db)
        let packet = try BackupCodec.encode(backup.export(version: "1.2"))
        try backup.restore(BackupCodec.decode(packet), merge: false)
        let saved = try XCTUnwrap(repo.list(SessionReturn.self).first)
        XCTAssertEqual(saved.profit, 8)
        XCTAssertEqual(saved.revisions?.last?.priorProfit, 10)
        XCTAssertEqual(saved.benchmarks["SPX"], 0.0125)
        XCTAssertEqual(saved.benchmarks["NDX"], 0.03)
    }
    #endif
}
