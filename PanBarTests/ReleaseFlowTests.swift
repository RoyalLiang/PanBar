#if canImport(GRDB)
import XCTest
import GRDB
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class ReleaseFlowTests: XCTestCase {
    private enum Check: Error { case failed(String) }

    /// Upgrade a real v7 SQLite schema, post an income entry, observe the
    /// close, import a broker statement and transfer twice to a second Mac.
    func testUpgradeReviewTransferAndRedaction() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let pool = try DatabasePool(path: folder.appendingPathComponent("legacy.sqlite").path)
        let peer = try DatabasePool(path: folder.appendingPathComponent("peer.sqlite").path)
        defer {
            try? pool.close()
            try? peer.close()
        }
        try Migrations.migrations().migrate(pool, upTo: "v7_portfolios")
        let clock = MarketClock()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Market.a.timeZone
        let close = clock.referenceClose(.a, at: calendar.startOfDay(for: Date()))
        let at = close.addingTimeInterval(180)
        let sym = SymbolID(code: "600519", market: .a)
        let row = Holding(symbol: sym, name: "SYNTHETIC", quantity: 60, costPrice: 96)
        let sale = Trade(
            date: close.addingTimeInterval(-2800), account: row.account, holdingID: row.id, symbol: sym, kind: .sell,
            quantity: 40, price: 110, fee: 2)
        let payload = try JSONEncoder().encode(sale)
        try await pool.write { db in
            try db.execute(
                sql:
                    "INSERT INTO holding(id,code,market,quantity,costPrice,currency,createdAt) VALUES(?, '600519','a','60','96','CNY',?)",
                arguments: [row.id.uuidString, at])
            try db.execute(
                sql: "INSERT INTO journal (kind,key,payload) VALUES('trade',?,?)",
                arguments: [sale.id.uuidString, payload])
        }
        try Migrations.register(pool)
        try Migrations.register(peer)
        let repo = PortfolioRepository(dbPool: pool)
        try SettingsRepository(dbPool: pool).set(SettingsRepository.Keys.baseCurrency, "CNY")
        let positions = try repo.loadPortfolio()
        guard positions.trades.count == 1, let h = positions.holdings.first else {
            throw Check.failed("v7 migration")
        }
        let cash = Trade(
            date: close.addingTimeInterval(-2200), account: h.account, holdingID: h.id, symbol: sym, kind: .dividend,
            quantity: 1, price: 25, fee: 1)
        try repo.post(cash, against: h)
        let quote = Quote(
            symbol: sym, name: "SYNTHETIC", price: 105, prevClose: 100, open: nil, high: nil, low: nil, volume: nil,
            currency: .cny, timestamp: close, isClosed: true)
        func compute(_ repo: PortfolioRepository) throws -> PortfolioSnapshot {
            let input = try repo.loadPortfolio().currentSession(at: at, clock: clock)
            return PortfolioService.assemble(input, updates: [sym: quote], cached: [:], converter: .empty, now: at)
        }
        let snapshot = try compute(repo)
        guard snapshot.attribution.total == 722, snapshot.todayPnL == 300,
            snapshot.attribution.rows.first?.fees == 3
        else { throw Check.failed("day attribution") }
        var recorder = ActivityRecorder()
        let observed = recorder.observe(snapshot, clock: clock)
        guard observed.first?.kind == .close, observed.first?.price == 722 else {
            throw Check.failed("closing summary")
        }
        try await repo.saveActivity(observed)
        var index = IndexQuote(
            descriptor: IndexCatalog.all[3], price: 102, prevClose: 100, change: 2, changePct: 0.02)
        index.quotedAt = close
        let sessions = SessionReturn.observations(snapshot, indices: [index], clock: clock)
        try await repo.recordSessions(sessions)
        let sender = SyncFolder(directory: folder, deviceID: UUID())
        let receiver = SyncFolder(directory: folder, deviceID: UUID())
        let ledger = CashLedger(account: Portfolio.defaultID, currency: .cny)
        let table = try BrokerTable(Data(CashImport.example(.cny).utf8))
        let imported = try table.preview(table.suggested, ledger: ledger).result
        let end = try XCTUnwrap(imported.lines.last)
        let classified = try imported.annotating(end, fx: nil, classes: [.stock: 5000, .bond: 2000])
        try await repo.saveLedger(classified, replacing: ledger)
        var note = DecisionNote(scope: nil, market: .a, now: at, evidence: "private-evidence")
        note.text = "PRIVATE NOTE BODY"
        try repo.saveNote(note)
        var rules = RiskPolicy()
        rules.enabled = [.security]
        let configured = try repo.configureRisk(rules, scope: nil, replacing: RiskPolicy())
        var crossed = configured
        let first = crossed.evaluate(snapshot, sessions: sessions, clock: clock)
        guard first.changes.first?.notify == true else { throw Check.failed("initial crossing") }
        try repo.persistRisk(crossed, replacing: configured)
        let source = try BackupStore(dbPool: pool).export(version: "synthetic")
        let encoded = String(decoding: try BackupCodec.encode(source), as: UTF8.self)
        guard !encoded.contains("PRIVATE NOTE BODY"), !encoded.contains("private-evidence"),
            source.cashCount == 6, source.schemaVersion == 4
        else { throw Check.failed("backup separation") }
        try await sender.publish(source)
        let peers = try await receiver.peers()
        guard let device = peers.first else { throw Check.failed("discover peers") }
        let received = try await receiver.read(device.deviceID, expecting: device.revision)
        let target = BackupStore(dbPool: peer)
        let localized = received.localizing(to: ["local": "keep", SettingsRepository.Keys.baseCurrency: "CNY"])
        try target.restore(localized, merge: false)
        try target.restore(localized, merge: true)
        let other = PortfolioRepository(dbPool: peer)
        let new = try compute(other)
        let restored = try target.export(version: "recipient")
        guard restored.trades?.count == 2, restored.sessions?.count == 1, restored.settings["local"] == "keep",
            new.attribution.total == 722
        else { throw Check.failed("repeated sync") }
        let curve = PerformanceCurve(try other.list(SessionReturn.self), benchmark: "SH000300")
        guard curve.matchedSessions == 1, let last = curve.points.last, abs(last.cumulative - 0.0722) < 1e-9 else {
            throw Check.failed("performance")
        }
        let insight = InsightRequest(snapshot: new, topic: .profit, chinese: true)
        let localRequest = try OllamaClient().makeRequest(model: .qwen, input: insight)
        let body = try XCTUnwrap(localRequest.httpBody)
        let wire = String(decoding: body, as: UTF8.self)
        guard wire.contains("7.22%"), !wire.contains(sym.code), !wire.contains("SYNTHETIC"), !wire.contains("722")
        else { throw Check.failed("AI redaction") }
        guard try other.notes(scope: nil).isEmpty, try repo.notes(scope: nil).count == 1 else {
            throw Check.failed("private notes")
        }
        var risk = try other.riskBook(scope: nil)
        guard risk.events.count == 1, risk.evaluate(snapshot, sessions: sessions, clock: clock).changes.isEmpty else {
            throw Check.failed("replayed alert")
        }
        let receivedLedger = try await other.cashLedger(account: ledger.account, currency: .cny)
        let cashReport = CashReport(receivedLedger)
        guard cashReport.gap == nil, cashReport.latestCash == 1398, cashReport.gain == 2200 else {
            throw Check.failed("cash ledger")
        }
        var scoped = new
        scoped.portfolioID = ledger.account
        let cashInsight = InsightRequest(snapshot: scoped, topic: .cash, chinese: true, cash: cashReport)
        for api in RemoteAPI.allCases {
            let profile = try RemoteProfile(
                api: api, address: "https://fixture.invalid/v1", model: "fixture", key: "synthetic-secret")
            let req = try RemoteAnalysisClient().makeRequest(profile: profile, input: cashInsight)
            let payload = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
            guard payload.contains("21.00%") else { throw Check.failed("missing return") }
            for value in [
                "synthetic-secret", "PRIVATE NOTE BODY", "example-deposit", "1398", "13200", "2026-03",
                ledger.account.uuidString, sym.code,
            ] where payload.contains(value) {
                throw Check.failed("cash prompt privacy")
            }
        }
        let assets = try await other.assetReport(account: ledger.account, base: .cny)
        XCTAssertEqual(assets.allocation[.bond], 2000)
        XCTAssertEqual(assets.allocation[.stock], 5000)
        XCTAssertEqual(assets.total, 13200)
        XCTAssertEqual(assets.gain, 2200)
    }
}
#endif
