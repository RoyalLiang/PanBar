#if canImport(GRDB)
import XCTest
import GRDB
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class PersistenceTests: XCTestCase {
    private var dir: URL!
    private var pool: DatabasePool!
    private var store: PortfolioRepository { PortfolioRepository(dbPool: pool) }
    private var backup: BackupStore { BackupStore(dbPool: pool) }
    private var item = Holding(symbol: apple, name: "A", quantity: 2, costPrice: 100)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pool = try DatabasePool(path: dir.appendingPathComponent("test.sqlite").path)
        try Migrations.register(pool)
        try store.append(holdings: [item])
        item = try XCTUnwrap(store.loadPortfolio().holdings.first)
    }

    override func tearDownWithError() throws {
        pool = nil
        if let dir { try FileManager.default.removeItem(at: dir) }
    }

    func testMainlandPositionUpdateIsIdempotentAndDoesNotInventTrades() throws {
        let account = Portfolio(name: "Ordinary", baseCurrency: .cny)
        try store.save(account)
        try store.select(account.id)
        let table = try MainlandPositions(Data(MainlandPositions.example.utf8))
        let lot = Holding(portfolioID: account.id, symbol: table.rows[0].symbol, name: "Alias", quantity: 700,
                          costPrice: 11, note: "Keep", industry: "Banks", inTicker: false)
        try store.append(holdings: [lot])
        let review = try MainlandPositions.Review(table, account: account, holdings: store.loadPortfolio().holdings)
        try store.applyPositions(review)
        let updated = try store.loadPortfolio()
        XCTAssertEqual(updated.holdings.count, 2)
        let result = try XCTUnwrap(updated.holdings.first { $0.id == lot.id })
        XCTAssertEqual(result.quantity, 800)
        XCTAssertEqual(result.costPrice, 9.856)
        XCTAssertEqual(result.name, "Alias")
        XCTAssertEqual(result.note, "Keep")
        XCTAssertEqual(result.industry, "Banks")
        XCTAssertFalse(result.inTicker)
        XCTAssertEqual(updated.adjustments.count, 2)
        XCTAssertTrue(updated.trades.isEmpty)
        XCTAssertThrowsError(try store.applyPositions(review))
        let next = try MainlandPositions.Review(table, account: account, holdings: updated.holdings)
        XCTAssertEqual(next.changeCount, 0)
        try store.applyPositions(next)
        let partial = try MainlandPositions(Data("证券代码,证券名称,股票余额,成本价\n600000,浦发银行,800,9.123".utf8))
        try store.applyPositions(MainlandPositions.Review(partial, account: account, holdings: updated.holdings))
        XCTAssertEqual(try store.loadPortfolio().holdings.count, 2)
        XCTAssertEqual(try store.loadPortfolio().adjustments.count, 2)
        XCTAssertEqual(try HoldingsRepository(dbPool: pool).all().count, 3)
    }

    func testMainlandReviewRejectsMergedScopeAndRollsBackIfTradeChangesLastRow() throws {
        let account = Portfolio(name: "Ordinary", baseCurrency: .cny)
        try store.save(account)
        let table = try MainlandPositions(Data(MainlandPositions.example.utf8))
        let lot = Holding(portfolioID: account.id, symbol: table.rows[1].symbol, name: "Second", quantity: 400, costPrice: 10)
        try store.append(holdings: [lot])
        let review = try MainlandPositions.Review(table, account: account, holdings: store.loadPortfolio().holdings)
        try store.select(nil)
        XCTAssertThrowsError(try store.applyPositions(review))
        try store.select(Portfolio.defaultID)
        XCTAssertThrowsError(try store.applyPositions(review))
        try store.select(account.id)
        let previous = try XCTUnwrap(store.loadPortfolio().holdings.first)
        let sale = Trade(date: Date(), account: account.id, holdingID: previous.id, symbol: previous.symbol,
                         kind: .sell, quantity: 100, price: 12, fee: 1)
        try store.post(sale, against: previous)
        XCTAssertThrowsError(try store.applyPositions(review))
        let after = try store.loadPortfolio()
        XCTAssertEqual(after.holdings.count, 1)
        XCTAssertEqual(after.holdings.first?.quantity, 300)
        XCTAssertTrue(after.adjustments.isEmpty)
        XCTAssertEqual(after.trades.count, 1)
    }

    func testWebSyncPersistsOnlyBoundPositionsAndStopsOnLocalChange() throws {
        let account = Portfolio(name: "Web", baseCurrency: .cny)
        try store.save(account)
        try store.select(account.id)
        let initial = try EastMoneyWeb.Snapshot(json:
            #"{"mask":"12****5678","rows":[["600000","示例","700","200","9.812"]]}"#)
        let next = try EastMoneyWeb.Snapshot(json:
            #"{"mask":"12****5678","rows":[["600000","示例","800","200","9.805"]]}"#)
        let now = try XCTUnwrap(QuoteClock.compact("20260605103000", market: .a))
        let review = try MainlandPositions.Review(initial.positions, account: account, holdings: [])
        let saved = try store.applyPositions(review)
        var grant = try EastMoneyWeb.Grant(snapshot: initial, account: account, saved: saved, now: now)
        XCTAssertEqual(try grant.update(next, at: now.addingTimeInterval(60), save: store.applyPositions), 1)
        XCTAssertEqual(try grant.update(next, at: now.addingTimeInterval(120), save: store.applyPositions), 0)
        let original = try XCTUnwrap(store.loadPortfolio().holdings.first)
        XCTAssertEqual(original.quantity, 800)
        XCTAssertEqual(original.costPrice, 9.805)
        var edited = original
        edited.quantity = 900
        try HoldingsRepository(dbPool: pool).upsert(edited, editing: original)
        XCTAssertThrowsError(try grant.update(initial, at: now.addingTimeInterval(180), save: store.applyPositions))
        XCTAssertEqual(try store.loadPortfolio().holdings.first?.quantity, 900)
        XCTAssertTrue(try store.loadPortfolio().trades.isEmpty)
        try store.select(nil)
        XCTAssertThrowsError(try grant.update(next, at: now.addingTimeInterval(180), save: store.applyPositions))
    }

    func testMigratingV6PreservesCostAndAccount() throws {
        let legacy = try DatabasePool(path: dir.appendingPathComponent("v6.sqlite").path)
        try Migrations.migrations().migrate(legacy, upTo: "v6_holding_sort_order")
        try legacy.write { db in
            try db.execute(sql: """
                INSERT INTO holding(id,code,market,quantity,costPrice,currency,createdAt)
                VALUES(?, 'aapl', 'us', '3', '91.4567', 'USD', ?)
                """, arguments: [UUID().uuidString, Date()])
        }
        try Migrations.register(legacy)
        try Migrations.register(legacy)
        let saved = try XCTUnwrap(PortfolioRepository(dbPool: legacy).loadPortfolio().holdings.first)
        XCTAssertEqual(saved.account, Portfolio.defaultID)
        XCTAssertEqual(saved.symbol, apple)
        XCTAssertEqual(saved.costPrice, Decimal(string: "91.4567"))
    }

    func testBoundedHistoryUsesMarketDayAndSkipsUnrelatedPayloads() async throws {
        let scope = UUID()
        func session(_ day: Int, _ market: Market, _ id: UUID?) -> SessionReturn {
            SessionReturn(portfolioID: id, market: market, day: "2026-06-\(day)",
                          profit: 5, capital: 100, benchmarks: [:])
        }
        let cutoff = ISO8601DateFormatter().date(from: "2026-06-11T17:00:00Z")!
        try await store.recordSessions([session(10, .us, scope), session(11, .us, scope), session(12, .us, scope),
                                        session(10, .a, scope), session(11, .a, scope), session(12, .a, scope),
                                        session(11, .us, nil)])
        // A corrupt unrelated payload should be outside the indexed read.
        try await pool.write { db in
            try db.execute(sql: "INSERT INTO journal(kind, key, payload) VALUES(?, ?, ?)",
                           arguments: [SessionReturn.kind,"all.hk.2026-06-10",Data("invalid".utf8)])
        }
        let recent = try await store.recentSessions(scope: scope, markets: [.us, .a, .a], through: cutoff, limit: 1)
        XCTAssertEqual(Set(recent.map(\.id)), [session(11, .us, scope).id, session(12, .a, scope).id])
        let single = try await store.recentSessions(scope: scope, markets: [.us], through: cutoff, limit: 2)
        XCTAssertEqual(single.map(\.day), ["2026-06-11", "2026-06-10"])
        let combined = try await store.recentSessions(scope: nil, markets: [.us], through: cutoff, limit: 2)
        XCTAssertEqual(combined, [session(11, .us, nil)])
    }

    func testAccountSelectionAndInclusion() throws {
        let account = Portfolio(name: "B", baseCurrency: .usd, included: false)
        try store.save(account)
        let second = Holding(portfolioID: account.id, symbol: apple, name: "B", quantity: 5, costPrice: 5)
        try store.append(holdings: [second])
        XCTAssertEqual(try store.loadPortfolio().holdings.map(\.id), [item.id])
        try store.select(account.id)
        XCTAssertEqual(try store.loadPortfolio().holdings.map(\.id), [second.id])
        XCTAssertEqual(try store.loadPortfolio().baseCurrency, .usd)
    }

    func testSaleAndReopening() throws {
        let sale = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                         kind: .sell, quantity: 2, price: 130, fee: 1)
        try store.post(sale, against: item)
        XCTAssertTrue(try store.loadPortfolio().holdings.isEmpty)
        XCTAssertEqual(try store.list(Trade.self).first?.realized, 59)
        XCTAssertThrowsError(try store.post(sale, against: item))
    }

    func testStaleEditorCannotResurrectAClosedHolding() throws {
        let sale = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                         kind: .sell, quantity: item.quantity, price: 130, fee: 1)
        try store.post(sale, against: item)
        var edit = item
        edit.industry = "Software"
        XCTAssertThrowsError(try HoldingsRepository(dbPool: pool).upsert(edit, editing: item))
        XCTAssertTrue(try store.loadPortfolio().holdings.isEmpty)
        XCTAssertEqual(try store.list(Trade.self).count, 1)
    }

    func testLinkedTradesKeepTheOriginalSymbol() throws {
        let dividend = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                             kind: .dividend, quantity: 1, price: 10, fee: 0)
        try store.post(dividend, against: item)
        var edit = item
        edit.symbol = microsoft
        XCTAssertThrowsError(try HoldingsRepository(dbPool: pool).upsert(edit, editing: item)) {
            guard case StoreError.linkedTrades = $0 else { return XCTFail("Wrong failure") }
        }
        XCTAssertEqual(try store.loadPortfolio().holdings.first?.symbol, apple)
    }

    func testManualReassignmentMarksBothSymbols() throws {
        var edit = item
        edit.symbol = microsoft
        try HoldingsRepository(dbPool: pool).upsert(edit, editing: item)
        let changes = try store.loadPortfolio().adjustments
        XCTAssertEqual(Set(changes.map(\.symbol)), [apple, microsoft])
    }

    func testDuplicateDividendCannotBePostedTwice() throws {
        let credit = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                           kind: .dividend, quantity: 1, price: 15, fee: 1)
        try store.post(credit, against: item)
        XCTAssertThrowsError(try store.post(credit, against: item))
        XCTAssertEqual(try store.list(Trade.self).count, 1)
    }

    func testEditingRulePreservesConcurrentTriggerAndPause() throws {
        var a = Alert(symbol: apple, name: "Test", condition: .priceAbove, threshold: 10)
        let alerts = AlertsRepository(dbPool: pool)
        try alerts.saveRule(a, editing: false)
        try alerts.record(a, quote: quote(apple), at: Date())
        try alerts.setActive(false, id: a.id)
        a.threshold = 15
        try alerts.saveRule(a, editing: true)
        let result = try XCTUnwrap(alerts.all().first)
        XCTAssertEqual(result.triggerCountToday, 1)
        XCTAssertFalse(result.isActive)
        XCTAssertEqual(result.threshold, 15)
        try alerts.delete(id: a.id)
        XCTAssertThrowsError(try alerts.saveRule(a, editing: true))
    }

    func testNoPartialCSVInsert() throws {
        let first = Holding(symbol: microsoft, name: "B", quantity: 1, costPrice: 10)
        XCTAssertThrowsError(try store.append(holdings: [first, item]))
        XCTAssertEqual(try store.loadPortfolio().holdings.map(\.id), [item.id])
    }

    func testAlertOnlySymbolAndHistory() throws {
        let a = Alert(symbol: microsoft, name: "MSFT", condition: .priceAbove, threshold: 10)
        let alerts = AlertsRepository(dbPool: pool)
        try alerts.upsert(a)
        XCTAssertEqual(try store.loadPortfolio().alertSymbols, [microsoft])
        try alerts.record(a, quote: quote(microsoft), at: Date())
        XCTAssertEqual(try alerts.active().first?.triggerCountToday, 1)
        XCTAssertEqual(try store.list(AlertEvent.self).first?.symbol, microsoft)
    }

    func testBackupRoundTripAndNoCredentials() throws {
        try SettingsRepository(dbPool: pool).set(BackupBundle.legacyKey, "fixture")
        let bundle = try backup.export(version: "test")
        XCTAssertNil(bundle.settings[BackupBundle.legacyKey])
        let data = try JSONEncoder().encode(bundle)
        try HoldingsRepository(dbPool: pool).deleteAll()
        try backup.restore(JSONDecoder().decode(BackupBundle.self, from: data), merge: false)
        XCTAssertEqual(try store.loadPortfolio().holdings, [item])
    }

    func testLegacyISOBackupIgnoresKey() throws {
        let json = """
        {"schemaVersion":1,"exportedAt":"2026-06-01T00:00:00Z","appVersion":"0.1",
         "holdings":[{"id":"\(item.id.uuidString)","name":"Apple","symbol":{"code":"aapl","market":"us"},
         "quantity":2,"costPrice":95.5,"currency":"USD","inTicker":true,"sortOrder":0,
         "createdAt":"2026-06-01T00:00:00Z"}],"watchlist":[],"alerts":[],
         "settings":{"finnhub_api_key":"test-secret","base_currency":"USD"}}
        """
        try backup.restore(BackupCodec.decode(Data(json.utf8)), merge: false)
        let input = try store.loadPortfolio()
        XCTAssertEqual(input.holdings.first?.costPrice, 95.5)
        XCTAssertEqual(input.holdings.first?.account, Portfolio.defaultID)
        XCTAssertEqual(input.holdings.first?.symbol, apple)
        XCTAssertNil(SettingsRepository(dbPool: pool).string(BackupBundle.legacyKey))
        XCTAssertEqual(input.baseCurrency, .usd)
    }

    func testJournalRestoresAfterAFullExit() throws {
        let sale = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                         kind: .sell, quantity: 2, price: 130, fee: 1)
        try store.post(sale, against: item)
        let data = try BackupCodec.encode(backup.export(version: "test"))
        let restored = try BackupCodec.decode(data)
        try backup.restore(restored, merge: false)
        XCTAssertEqual(try store.list(Trade.self).first?.realized, 59)
        XCTAssertTrue(try store.loadPortfolio().holdings.isEmpty)
    }

    func testTickerChangeCannotUndoTrade() throws {
        let sale = Trade(date: Date(), account: item.account, holdingID: item.id, symbol: apple,
                         kind: .sell, quantity: 1, price: 130, fee: 1)
        try store.post(sale, against: item)
        try HoldingsRepository(dbPool: pool).setInTicker(false, id: item.id)
        let remaining = try XCTUnwrap(store.loadPortfolio().holdings.first)
        XCTAssertEqual(remaining.quantity, 1)
        XCTAssertFalse(remaining.inTicker)
    }

    func testRestoredCloseShowsEstimateOnlyForItsSession() async throws {
        let stamp = try XCTUnwrap(QuoteClock.compact("20260605164500", market: .a))
        let holding = Holding(symbol: mainland, name: "A", quantity: 100, costPrice: 80)
        let input = PortfolioInputs(holdings: [holding], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let cache = QuoteCacheRepository(dbPool: pool)
        try await cache.upsertMany([mainland: quote(mainland, price: 105, previous: 100, at: stamp)])
        let restored = store.savedQuotes()
        for (day, amount) in [("20260606130000", Decimal(500)), ("20260608093100", nil)] {
            let now = try XCTUnwrap(QuoteClock.compact(day, market: .a))
            let snap = PortfolioService.assemble(input, updates: [:], cached: restored, converter: .empty, now: now)
            XCTAssertEqual(MenuWidget.session.read(snap).amount, amount)
            XCTAssertNil(snap.attribution.total)
            XCTAssertNil(DailyValue(snap))
        }
    }

    func testOfflineSwitchLoadsSelectedCache() async throws {
        let repo = store
        let other = Portfolio(name: "B", baseCurrency: .usd)
        try await Task.detached {
            try repo.save(other)
            try repo.append(holdings: [Holding(portfolioID: other.id, symbol: microsoft, name: "B", quantity: 2, costPrice: 85)])
            try repo.select(other.id)
        }.value
        let cache = QuoteCacheRepository(dbPool: pool)
        try await cache.upsertMany([apple: quote(apple), microsoft: quote(microsoft)])
        let service = PortfolioService(store: repo, provider: TencentProvider(), fx: FXService(provider: EastMoneyFXProvider()))
        let value = try await service.localSnapshot(cached: [apple: quote(apple)], openMarkets: [])
        XCTAssertEqual(value.portfolioID, other.id)
        XCTAssertEqual(value.totalAssets, 240)
        XCTAssertEqual(value.cachedSymbols, [microsoft])
        XCTAssertNil(value.allQuotes[apple])
        XCTAssertNil(DailyValue(value))
    }

    func testMergeIsIdempotent() throws {
        var bundle = try backup.export(version: "test")
        bundle.holdings.append(Holding(symbol: mainland, name: "B", quantity: 1, costPrice: 1))
        for _ in 1...2 { try backup.restore(bundle, merge: true) }
        XCTAssertEqual(try store.loadPortfolio().holdings.count, 2)
    }

    func testInvalidBackupCannotClearHoldings() throws {
        var bundle = try backup.export(version: "test")
        bundle.holdings[0].quantity = -1
        XCTAssertThrowsError(try backup.restore(bundle, merge: false))
        XCTAssertEqual(try store.loadPortfolio().holdings, [item])
    }

    func testRollbackAfterDelete() throws {
        let bundle = try backup.export(version: "test")
        try pool.write { db in
            try db.execute(sql: """
                CREATE TRIGGER simulate_failure BEFORE INSERT ON holding
                BEGIN SELECT RAISE(ABORT, 'test failure'); END
                """)
        }
        XCTAssertThrowsError(try backup.restore(bundle, merge: false))
        XCTAssertEqual(try store.loadPortfolio().holdings, [item])
    }
}
#endif
