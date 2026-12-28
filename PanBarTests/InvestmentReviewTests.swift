import XCTest

#if canImport(GRDB)
import GRDB
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class InvestmentReviewTests: XCTestCase {
    private let account = Portfolio.defaultID
    private var empty: CashLedger { CashLedger(account: account, currency: .cny) }
    private let cn = """
        交收日期,流水号,币种,业务名称,发生金额,佣金,印花税,总资产
        20260301,opening,人民币,期初余额,"10,000",,,10000
        2026/03/02,deal,CNY,证券买入,"(1,000.00)",2,1,
        20260303,sell,CNY,证券卖出,500,1.5,0.5,
        20260304,div,CNY,红利入账,25,0,5,
        20260305,ending,CNY,期末余额,9515,,,11000
        """

    func testChineseMappingNetAndGrossModesAndIdempotence() throws {
        let table = try BrokerTable(Data(("\u{feff}" + cn).utf8))
        let net = try table.preview(table.suggested, ledger: empty)
        XCTAssertEqual(net.gap?.difference, -10)
        var mapping = table.suggested
        mapping.gross = true
        let gross = try table.preview(mapping, ledger: empty)
        XCTAssertNil(gross.gap)
        XCTAssertEqual(gross.additions.map(\.delta), [0, -1003, 498, 20, 0])
        XCTAssertEqual(CashReport(gross.result).gain, 1000)
        let duplicate = try table.preview(mapping, ledger: gross.result)
        XCTAssertEqual(duplicate.skipped, 5)
        var altered = gross.result
        let first = try XCTUnwrap(altered.lines.first)
        altered = try altered.annotating(first, fx: nil, classes: [:])
        XCTAssertEqual(try table.preview(mapping, ledger: altered).result, altered)
        mapping.columns[.date] = mapping.columns[.reference]
        XCTAssertThrowsError(try table.preview(mapping, ledger: empty))
    }

    func testMultiCurrencyFilterAndManualColumns() throws {
        let file = """
            ref;Trade Date;Settle Date;Action;Currency;Net Amount
            a;2026-02-27;2026-03-02;bought;USD;-100.50
            b;2026-02-28;2026-03-03;sold;CNY;222.24
            """
        for separator in [";", "\t", ","] {
            let table = try BrokerTable(Data(file.replacingOccurrences(of: ";", with: separator).utf8))
            var map = table.suggested
            XCTAssertThrowsError(try table.preview(map, ledger: empty))
            map.columns[.reference] = 0
            XCTAssertThrowsError(try table.preview(map, ledger: empty))
            map.filterCurrency = true
            let imported = try table.preview(map, ledger: empty)
            XCTAssertEqual(imported.ignored, 1)
            XCTAssertEqual(imported.result.lines.first?.day, "2026-03-03")
            XCTAssertEqual(imported.result.lines.first?.amount, Decimal(string: "222.24"))
        }
    }

    func testUnknownSignsCurrenciesAndMalformedAmountsFailClosed() throws {
        for (a, b) in [
            ("证券卖出", "unknown"), ("CNY", "JPY"), ("500,", "-500,"), ("1,000.00", "1,0.00"),
            ("20260303", "20260229"), ("deal", "opening"),
        ] {
            let table = try BrokerTable(Data(cn.replacingOccurrences(of: a, with: b).utf8))
            XCTAssertThrowsError(try table.preview(table.suggested, ledger: empty))
        }
    }

    private func books() throws -> [CashLedger] {
        let home = try empty.adding([
            CashLine(id: "a", day: "2026-03-01", action: .balance, amount: 1000, equity: 2000),
            CashLine(id: "pair", day: "2026-03-02", action: .exchangeOut, amount: 700, equity: nil),
            CashLine(
                id: "z", day: "2026-03-11", action: .balance, amount: 300, equity: 1400,
                classes: [.etf: 900, .bond: 200]),
        ])
        let usd = try CashLedger(account: account, currency: .usd).adding([
            CashLine(
                id: "a", day: "2026-03-01", action: .balance, amount: 0, equity: 100,
                fx: HistoricRate(base: .cny, value: 7)),
            CashLine(id: "pair", day: "2026-03-02", action: .exchangeIn, amount: 100, equity: nil),
            CashLine(
                id: "private-ref", day: "2026-03-06", action: .deposit, amount: 50, equity: nil,
                fx: HistoricRate(base: .cny, value: 7)),
            CashLine(
                id: "z", day: "2026-03-11", action: .balance, amount: 150, equity: 260,
                fx: HistoricRate(base: .cny, value: 8), classes: [.stock: 90, .fund: 10]),
        ])
        return [home, usd]
    }

    func testValuationHistoricalRatesAndInternalTransfers() throws {
        let books = try books()
        let r = AssetReport(account: account, base: .cny, ledgers: books)
        XCTAssertNil(r.issue)
        XCTAssertEqual(r.total, 3480)
        XCTAssertEqual(r.net, 350)
        XCTAssertEqual(r.gain, 430)
        XCTAssertEqual(r.allocation, [.cash: 1500, .stock: 720, .etf: 900, .bond: 200, .fund: 80, .other: 80])
        let gross = 1 + (try XCTUnwrap(r.moneyWeighted))
        XCTAssertEqual(2700 * gross + 350 * sqrt(gross), 3480, accuracy: 1e-8)
        XCTAssertEqual(CashReport(books[1]).netExternal, 150)
        XCTAssertEqual(AssetReport(account: UUID(), base: .cny, ledgers: books).issue, .balances)
    }

    func testUnpairedFXMissingRatesAndMismatchNeverInventReturn() throws {
        var ledgers = try books()
        let unpaired = AssetReport(account: account, base: .cny, ledgers: [ledgers[0]])
        XCTAssertEqual(unpaired.issue, .exchange)
        XCTAssertNil(unpaired.gain)
        let usd = ledgers[1]
        for i in [0, 2, 3] {
            ledgers[1] = try usd.annotating(usd.lines[i], fx: nil, classes: nil)
            let partial = AssetReport(account: account, base: .cny, ledgers: ledgers)
            XCTAssertNil(partial.gain)
            XCTAssertEqual(partial.issue, .fx)
            XCTAssertEqual(partial.total == nil, i == 3)
        }
        ledgers[1] = usd.removing(usd.lines[3])
        XCTAssertEqual(AssetReport(account: account, base: .cny, ledgers: ledgers).issue, .dates)
        ledgers[1] = usd.removing(usd.lines[2])
        XCTAssertEqual(AssetReport(account: account, base: .cny, ledgers: ledgers).issue, .gap)
        XCTAssertThrowsError(try usd.annotating(usd.lines[3], fx: nil, classes: [.stock: 111]))
        XCTAssertThrowsError(try usd.annotating(usd.lines[2], fx: HistoricRate(base: .cny, value: 0), classes: nil))
        XCTAssertThrowsError(try usd.annotating(usd.lines[0], fx: nil, classes: [.cash: 1]))
    }

    func testPerPortfolioPreferencesAndRedactedAllocationDifferences() throws {
        let suite = "PanBar.Tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ReviewPreferences(scope: account, defaults: defaults)
        let other = ReviewPreferences(scope: nil, defaults: defaults)
        let preset = ReviewPreset(
            topic: .allocation, period: ReviewSelection(interval: .week), focus: .verify,
            currency: .usd, source: .statement, categories: [.stock])
        try prefs.save(preset)
        XCTAssertEqual(prefs.preset, preset)
        XCTAssertNil(other.preset)
        var snap = PortfolioSnapshot.empty
        snap.portfolioID = account
        var ledgers = try books()
        func mark() throws -> AllocationMark {
            let r = AssetReport(account: account, base: .cny, ledgers: ledgers)
            return try XCTUnwrap(AllocationMark(snapshot: snap, source: .statement, report: r, now: Date()))
        }
        let old = try mark()
        try prefs.save(old)
        XCTAssertNil(other.mark(.statement))
        XCTAssertNil(prefs.mark(.live))
        XCTAssertThrowsError(try other.save(old))
        let row = ledgers[1].lines[3]
        ledgers[1] = try ledgers[1].annotating(row, fx: row.fx, classes: [.stock: 70, .fund: 30])
        let value = InsightRequest(
            snapshot: snap, topic: .allocation, chinese: false,
            allocation: try mark(), baseline: prefs.mark(.statement), categories: [.stock])
        XCTAssertTrue(value.prompt.contains("-4.60 percentage points"))
        XCTAssertEqual(value.facts.count, 1)
        for api in RemoteAPI.allCases {
            let service = try RemoteProfile(
                api: api, address: "https://fixture.invalid", model: "demo", key: "test-secret")
            let req = try RemoteAnalysisClient().makeRequest(profile: service, input: value)
            let payload = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
            for word in ["test-secret", "private-ref", account.uuidString, "2026-03", "3480", "fund weight"] {
                XCTAssertFalse(payload.contains(word))
            }
        }
        prefs.clear()
        XCTAssertNil(prefs.preset)
        XCTAssertNil(prefs.mark(.statement))
    }

    #if canImport(GRDB)
    func testV10MigrationAndV4TransferPreserveClassesTransfersAndRates() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        let pool = try DatabasePool(path: path.appendingPathComponent("v10.sqlite").path)
        defer { try? pool.close() }
        try Migrations.migrations().migrate(pool, upTo: "v10_private_review_notes")
        try Migrations.register(pool)
        let repo = PortfolioRepository(dbPool: pool)
        let item = Holding(symbol: apple, name: "Test", quantity: 3, costPrice: 150, assetClass: .etf)
        try repo.append(holdings: [item])
        for ledger in try books() {
            try await repo.saveLedger(ledger, replacing: CashLedger(account: account, currency: ledger.currency))
        }
        let store = BackupStore(dbPool: pool)
        let exported = try BackupCodec.decode(BackupCodec.encode(store.export(version: "2.0.0")))
        let peer = try DeviceSnapshot.decode(DeviceSnapshot(deviceID: UUID(), bundle: exported).encoded())
        try store.restore(peer.payload, merge: false)
        try store.restore(peer.payload, merge: true)
        let report = try await repo.assetReport(account: account, base: .cny)
        XCTAssertEqual(report.gain, 430)
        XCTAssertEqual(try repo.loadPortfolio().holdings.first?.assetClass, .etf)
        let legacy = try BackupCodec.decode(
            Data(
                """
                {"schemaVersion":3,"exportedAt":"2026-06-01T00:00:00Z","appVersion":"1.5.0",
                "portfolios":[],"holdings":[],"watchlist":[],"alerts":[],"settings":{},"events":[],"daily":[],"trades":[],
                "cashLedgers":[{"currency":"USD","account":"\(account.uuidString)","lines":[
                {"id":"x","day":"2026-03-01","action":"deposit","amount":1}]}]}
                """.utf8))
        try store.restore(legacy, merge: true)
        XCTAssertEqual(try store.export(version: "2.0.0").cashCount, 8)
    }
    #endif
}
