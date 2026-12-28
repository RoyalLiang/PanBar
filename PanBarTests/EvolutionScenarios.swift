import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif
#if canImport(GRDB)
import GRDB
#endif

private final class ProbeRules: AlertStore {
    var rule = Alert(symbol: apple, name: "AAPL", condition: .priceAbove, threshold: 120,
                     secondaryCondition: .weightAbove, secondaryThreshold: 0.3,
                     conditionLogic: .or)
    func active() throws -> [Alert] { [rule] }
    func record(_ alert: Alert, quote: Quote, at date: Date, evidence: AlertEvidence?) throws {}
}
@MainActor private final class ProbeNotices: AlertNotifying {
    func send(identifier: String, title: String, body: String, sound: Bool) {}
}

private actor ProbeFeed: QuoteProvider {
    let id = "probe"
    let supportedMarkets: Set<Market> = [.a]
    let answer: Quote
    private(set) var attempts = 0
    init(_ answer: Quote) { self.answer = answer }
    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        attempts += 1
        return [answer.symbol: answer]
    }
}

final class EvolutionScenarios: XCTestCase {
    func testOldQuoteFromPrimaryDuringSession() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-06-01T02:00:00Z")!
        let old = ProbeFeed(quote(mainland, price: 101, previous: 100, at: now.addingTimeInterval(-1200)))
        let recent = ProbeFeed(quote(mainland, price: 105, previous: 100, at: now))
        let providers = ProviderOrchestrator(providers: [.tencent: old, .eastmoney: recent],
                                             preferences: [.a: ProviderPreference(order: [.tencent, .eastmoney],
                                                                                enabled: [.tencent:true,.eastmoney:true])], now: { now })
        let values = try await providers.fetch([mainland])
        let backupCalls = await recent.attempts
        let q = try XCTUnwrap(values[mainland])
        XCTAssertEqual(q.price, 105)
        XCTAssertTrue(q.isRecent(at: now))
        XCTAssertEqual(backupCalls, 1)
    }

    func testIntradayBuy() throws {
        let now = ISO8601DateFormatter().date(from: "2026-06-01T02:00:00Z")!
        var position = Holding(symbol: mainland, name: "Example", quantity: 0, costPrice: 0)
        var buy = Trade(date: now.addingTimeInterval(-600), account: position.account,
                        holdingID: position.id, symbol: mainland, kind: .buy,
                        quantity: 100, price: 110, fee: 0)
        try buy.apply(to: &position)
        let input = PortfolioInputs(holdings: [position], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let prices = [mainland: quote(mainland, price: 105, previous: 100, at: now)]
        let snap = PortfolioService.assemble(input, updates: prices, cached: [:], converter: .empty, now: now)
        XCTAssertEqual(snap.todayPnL, 500)
        XCTAssertEqual(snap.allTimePnL, -500)
    }

    @MainActor func testMixedOrWithMissingFX() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-06-05T19:00:00Z")!
        let h = Holding(symbol: apple, name: "AAPL", quantity: 1, costPrice: 100)
        let input = PortfolioInputs(holdings: [h], watchlist: [], alertSymbols: [apple], baseCurrency: .cny)
        let prices = [apple: quote(apple, price: 121, at: now)]
        let rules = ProbeRules()
        let engine = AlertEngine(alertsRepo: rules, notifier: ProbeNotices())
        let snap = PortfolioService.assemble(input, updates: prices, cached: [:], converter: .empty, now: now)
        let mixed = try engine.evaluate(quotes: prices, snapshot: snap, now: now).count
        rules.rule.secondaryCondition = nil
        rules.rule.secondaryThreshold = nil
        let priceOnly = try engine.evaluate(quotes: prices, snapshot: snap, now: now).count
        XCTAssertEqual(mixed, 1)
        XCTAssertEqual(priceOnly, 1)
    }

    func testMarketClosedAndProviderReturnsPreviousWeeksQuote() {
        let now = ISO8601DateFormatter().date(from: "2026-06-06T12:00:00Z")!
        let h = Holding(symbol: mainland, name: "Example", quantity: 100, costPrice: 100)
        let input = PortfolioInputs(holdings: [h], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let prices = [mainland: quote(mainland, at: ISO8601DateFormatter().date(from: "2026-05-29T07:00:00Z")!)]
        let snap = PortfolioService.assemble(input, updates: prices, cached: [:], converter: .empty, now: now)
        XCTAssertTrue(snap.hasEstimate)
        XCTAssertNil(DailyValue(snap))
    }

    #if canImport(GRDB)
    private func simulateMerge(incomingIsOlder: Bool) throws -> (Decimal,Int,Decimal) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pool = try DatabasePool(path: dir.appendingPathComponent("probe.sqlite").path)
        defer { try? pool.close() }
        try Migrations.register(pool)
        let repo = PortfolioRepository(dbPool: pool)
        let store = BackupStore(dbPool: pool)
        let h = Holding(symbol: apple, name: "AAPL", quantity: 0, costPrice: 0)
        try repo.post(Trade(date: Date(), account: h.account, holdingID: h.id, symbol: apple,
                            kind: .buy, quantity: 2, price: 100, fee: 0), against: h)
        let open = try BackupCodec.encode(store.export(version: "0.4.0"))
        let held = try XCTUnwrap(repo.loadPortfolio().holdings.first)
        try repo.post(Trade(date: Date(), account: h.account, holdingID: h.id, symbol: apple,
                            kind: .sell, quantity: 2, price: 130, fee: 1), against: held)
        let closed = try BackupCodec.encode(store.export(version: "0.4.0"))
        XCTAssertTrue(try repo.loadPortfolio().holdings.isEmpty)
        if !incomingIsOlder {
            try store.restore(BackupCodec.decode(open), merge: false)
        }
        let incoming = try BackupCodec.decode(incomingIsOlder ? open : closed)
        XCTAssertEqual(try store.mergeConflicts(incoming), [apple])
        try store.restore(incoming, merge: true)
        let stock = try repo.loadPortfolio().holdings.reduce(Decimal.zero) { $0 + $1.quantity }
        let trades = try repo.list(Trade.self)
        return (stock, trades.count, trades.reduce(Decimal.zero) { $0 + $1.realized })
    }

    func testMergeBeforeAndAfterExit() throws {
        for incomingIsOlder in [true, false] {
            let (quantity, count, realized) = try simulateMerge(incomingIsOlder: incomingIsOlder)
            XCTAssertEqual(quantity, incomingIsOlder ? 0 : 2)
            XCTAssertEqual(count, incomingIsOlder ? 2 : 1)
            XCTAssertEqual(realized, incomingIsOlder ? 59 : 0)
        }
    }
    #endif
}
