import XCTest
#if canImport(GRDB)
import GRDB
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class DecisionReviewTests: XCTestCase {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private let week = ReviewSelection(market: .us, benchmark: "SPX", interval: .week)
    private var now: Date { date("2026-06-08T18:00:00Z") }
    private var sessions: [SessionReturn] {
        let days = (26...29).map { "2026-05-\($0)" } + (1...8).map { "2026-06-0\($0)" }
        return days.filter { $0 != "2026-06-06" && $0 != "2026-06-07" }.map {
            SessionReturn(portfolioID: nil, market: .us, day: $0, profit: 1, capital: 100, benchmarks: ["SPX": 0])
        }
    }

    func testWeekIsCompleteAcrossHolidayAndSkipsCurrentMonday() throws {
        let report = PeriodReview(sessions, scope: nil, selection: week, asOf: now)
        XCTAssertEqual(report.current.rows.count, 5)
        XCTAssertEqual(report.previous?.rows.count, 4)
        XCTAssertEqual(report.coverage?.range, "2026-06-01 – 2026-06-07")
        XCTAssertEqual(report.priorCoverage?.range, "2026-05-25 – 2026-05-31")
        XCTAssertEqual(report.available, report.required)
        let coverage = try XCTUnwrap(report.coverage)
        XCTAssertFalse(coverage.complete(report.current.rows + [try XCTUnwrap(report.current.rows.first)]))
        let gap = sessions.filter { $0.day != "2026-06-02" }
        let partial = PeriodReview(gap, scope: nil, selection: week, asOf: now)
        XCTAssertEqual(partial.available, 4)
        XCTAssertNil(partial.previous)
        XCTAssertNil(PeriodReview(Array(sessions.dropFirst()), scope: nil, selection: week, asOf: now).previous)
    }

    func testMonthAndWeekUseExchangeLocalTimeEvenAcrossDST() {
        let turn = date("2026-07-01T02:00:00Z")
        let us = ReviewSelection(market: .us, interval: .month)
        let sh = ReviewSelection(market: .a, interval: .month)
        XCTAssertEqual(ReportCoverage.window(us, at: turn, prior: false)?.range, "2026-05-01 – 2026-05-31")
        XCTAssertEqual(ReportCoverage.window(sh, at: turn, prior: false)?.range, "2026-06-01 – 2026-06-30")
        let weekStart = date("2026-03-09T04:10:00Z")
        XCTAssertEqual(ReportCoverage.window(week, at: weekStart, prior: false)?.range, "2026-03-02 – 2026-03-08")
        let january = ReportCoverage.window(sh, at: date("2027-02-02T00:00:00Z"), prior: false)
        XCTAssertEqual(january?.verified, true)
        XCTAssertEqual(january?.expected.count, 20)
        let unknown = ReportCoverage.window(sh, at: date("2028-02-02T00:00:00Z"), prior: false)
        XCTAssertEqual(unknown?.verified, false)
    }

    func testReviewFollowsTradingDaysAndShortCloses() {
        var note = DecisionNote(scope: nil, market: .us, now: date("2026-07-02T18:00:00Z"))
        note.schedule(after: 1, from: note.created)
        XCTAssertEqual(note.followUp, date("2026-07-06T20:01:00Z"))
        XCTAssertFalse(note.due(at: note.followUp.addingTimeInterval(-1)))
        XCTAssertTrue(note.due(at: note.followUp))
        note.schedule(after: 1, from: date("2026-11-25T13:00:00Z"))
        XCTAssertEqual(note.followUp, date("2026-11-27T18:01:00Z"))
        XCTAssertFalse(note.provisional)
        note.schedule(after: 1, from: date("2028-03-20T18:00:00Z"))
        XCTAssertTrue(note.provisional)
        note.text = " "
        XCTAssertFalse(note.valid)
        note.text = "Recheck exposure"
        XCTAssertTrue(note.valid)
        note.completed = note.followUp
        XCTAssertFalse(note.valid)
        note.outcome = "Reduced"
        XCTAssertTrue(note.valid)
        XCTAssertFalse(note.due(at: note.followUp))
        note.text = String(repeating: "x", count: 4001)
        XCTAssertFalse(note.valid)
    }

    func testPartialReportHasEvidenceAndWarnsTheModel() throws {
        let gap = sessions.filter { $0.day != "2026-06-02" }
        let period = PeriodReview(gap, scope: nil, selection: week, asOf: now)
        let note = DecisionNote.snapshot(scope: nil, selection: week, period: period, now: now)
        XCTAssertTrue(try XCTUnwrap(note.evidence).contains("2026-06-01"))
        XCTAssertTrue(try XCTUnwrap(note.evidence).contains(L("report.partial")))
        let snapshot = PortfolioSnapshot(baseCurrency: .usd, totalAssets: 0, totalCost: 0,
            todayPnL: 0, todayPnLPct: 0, allTimePnL: 0, allTimePnLPct: 0, positions: [], allQuotes: [:], asOf: now)
        let request = InsightRequest(snapshot: snapshot, topic: .period, chinese: true, sessions: gap, period: week)
        let subset = request.selecting(["F2"], focus: .highlights)
        XCTAssertEqual(subset.facts.count, 1)
        XCTAssertTrue(subset.instructions.contains("覆盖限制"))
        XCTAssertTrue(request.prompt.contains("上个自然周"))
        XCTAssertTrue(request.prompt.contains("区间不完整"))
        XCTAssertFalse(request.prompt.contains("2026-06-01"))
        XCTAssertFalse(request.prompt.contains("SPX"))
        XCTAssertTrue(request.prompt.contains("无法与前期比较"))
    }

    #if canImport(GRDB)
    func testPrivateNotesStayLocalPreserveOriginAndRejectStaleWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabasePool(path: dir.appendingPathComponent("test.sqlite").path)
        defer { try? db.close() }
        try Migrations.register(db)
        let repo = PortfolioRepository(dbPool: db)
        var note = DecisionNote(scope: UUID(), market: .us, now: Date(), evidence: "real-evidence", sourceID: "source-id")
        XCTAssertThrowsError(try repo.saveNote(note))
        note.text = "private-decision"
        try repo.saveNote(note)
        XCTAssertThrowsError(try repo.saveNote(note))
        XCTAssertEqual(try repo.notes(scope: note.scope), [note])
        XCTAssertTrue(try repo.notes(scope: nil).isEmpty)
        var change = note
        change.followUp = change.followUp.addingTimeInterval(1)
        XCTAssertThrowsError(try repo.saveNote(change, replacing: note))
        change = note
        change.outcome = "private-outcome"
        change.completed = note.followUp
        try repo.saveNote(change, replacing: note)
        XCTAssertThrowsError(try repo.saveNote(change, replacing: note))
        XCTAssertThrowsError(try repo.removeNote(note))
        let store = BackupStore(dbPool: db)
        let data = try BackupCodec.encode(store.export(version: "1.4.0"))
        let json = String(decoding: data, as: UTF8.self)
        for item in [change.text, change.outcome, "real-evidence", "source-id", note.id.uuidString] {
            XCTAssertFalse(json.contains(item))
        }
        try store.restore(BackupCodec.decode(data), merge: false)
        XCTAssertEqual(try repo.notes(scope: nil, includeOtherScopes: true), [change])
        try repo.removeNote(change)
        XCTAssertTrue(try repo.notes(scope: nil, includeOtherScopes: true).isEmpty)
    }
    #endif
}
