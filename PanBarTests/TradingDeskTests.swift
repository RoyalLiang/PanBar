import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class TradingDeskTests: XCTestCase {
    private let start = TradingMarket.sample(step: 0)
    private func sample() -> TradingDesk { TradingDesk(book: .sample(.eastmoney)) }
    private func rule(_ desk: TradingDesk, automatic: Bool = true, side: BrokerSimulation.Side = .buy,
                      limit: String = "10", low: Decimal? = 9.5, high: Decimal? = 10.8) throws -> TradingDesk.Rule {
        let order = try desk.book.preview(side, code: "600000", quantity: "200", limit: limit)
        return TradingDesk.Rule(order: order, lower: low, upper: high, automatic: automatic)
    }

    func testAgentBudgetReviewRepricingAndSingleUse() throws {
        var d = sample()
        try d.propose(.sample, budget: 3099, market: start)
        let draft = try XCTUnwrap(d.draft)
        XCTAssertEqual(draft.order.shares, 300)
        XCTAssertEqual(draft.order.amount, 3000)
        XCTAssertTrue(d.book.orders.isEmpty)
        XCTAssertThrowsError(try d.confirm(draft, market: .sample(step: 1)))
        XCTAssertNil(d.draft)
        XCTAssertThrowsError(try d.confirm(draft, market: start))
        try d.propose(.sample, budget: 3000, market: start)
        try d.confirm(XCTUnwrap(d.draft), market: start)
        XCTAssertThrowsError(try d.confirm(draft, market: start))
        XCTAssertEqual(d.book.cash, 17000)
        let order = try XCTUnwrap(d.book.orders.first)
        try d.fill(order, shares: 100, market: start)
        try d.cancel(d.book.orders[0], at: start.now)
        XCTAssertEqual(d.book.cash, 19000)
        XCTAssertEqual(d.committed, 1000)
        XCTAssertEqual(d.book.positions["600000"], .init(total: 900, sellable: 500))
        XCTAssertThrowsError(try d.propose(.sample, budget: 999, market: start))
    }

    func testVerifiedResearchAndRemoteSelectionAreBoundToSourceAndRevision() throws {
        let f = ResearchFixture()
        var book = ResearchBook(scope: Portfolio.defaultID, symbol: f.symbol)
        book.automatic = true
        let prices: [PriceBar] = f.grid.days.suffix(64).enumerated().map { index, day in
            let price = 20 + Double(index) * 0.1
            return PriceBar(day: day, open: price, high: price + 0.02, low: price - 0.02, close: price,
                            volume: index == 63 ? 180 : 100)
        }
        book.apply(.bars(prices))
        book.rebuild(calendar: f.grid, sessions: [])
        let profile = try RemoteProfile(api: .chat, address: "https://example.invalid", model: "test", key: "fixture")
        let grant = AgentGrant(scope: book.scope, symbols: [book.symbol], options: AgentOptions(), profile: profile)
        let work = try XCTUnwrap(AgentWork(grant: grant, book: book, cycle: .daily, now: f.now, clock: MarketClock()))
        let finding = InsightFinding(fact: work.request.facts[0], explanation: work.signals[0].check)
        let remote = try work.report([finding], at: f.now)
        var ledger = AgentLedger(grant: grant)
        ledger.record(remote, error: nil, now: f.now)
        let signal = try TradingSignal(book: book, calendar: f.grid, ledger: ledger, now: f.now)
        XCTAssertEqual(signal.origin, .remote)
        XCTAssertEqual(signal.explanation, finding.explanation)
        XCTAssertEqual(signal.side, .buy)
        var demo = sample()
        XCTAssertThrowsError(try demo.propose(signal, budget: 3000, market: start))
        let index = try XCTUnwrap(book.cards.firstIndex(where: { $0.cadence == .daily }))
        book.cards[index].revision += 1
        XCTAssertEqual(try TradingSignal(book: book, calendar: f.grid, ledger: ledger, now: f.now).origin, .rules)
        book.cards[index].highlights = [0]
        book.cards[index].modelID = LocalModel.system.rawValue
        XCTAssertEqual(try TradingSignal(book: book, calendar: f.grid, ledger: ledger, now: f.now).origin, .local)
        book.automatic = false
        XCTAssertThrowsError(try TradingSignal(book: book, calendar: f.grid, ledger: ledger, now: f.now))
        var conflict = try f.sample()
        conflict.automatic = true
        XCTAssertThrowsError(try TradingSignal(book: conflict, calendar: f.grid, ledger: ledger, now: f.now))
    }

    func testCapsReserveAndPendingExposure() throws {
        var d = sample()
        try d.configure(.init(single: 3000, turnover: 5000, reserve: 15000, weight: 35), at: start.now)
        let buy = try rule(d).order
        try d.preview(buy, market: start)
        try d.confirm(XCTUnwrap(d.draft), market: start)
        XCTAssertThrowsError(try d.configure(.init(), at: start.now))
        XCTAssertThrowsError(try d.preview(rule(d).order, market: start)) // 1,200 / 3,040
        let other = try d.book.preview(.buy, code: "000001", quantity: "200", limit: "12")
        try d.preview(other, market: start)
        try d.confirm(XCTUnwrap(d.draft), market: start)
        XCTAssertEqual(d.committed, 4400)
        XCTAssertThrowsError(try d.preview(rule(d).order, market: start))
        try d.cancel(other, at: start.now)
        try d.cancel(buy, at: start.now)
        XCTAssertEqual(d.committed, 0)
        try d.configure(.init(single: 3000, turnover: 5000, reserve: 19000), at: start.now)
        XCTAssertThrowsError(try d.propose(.sample, budget: 999, market: start))
        XCTAssertThrowsError(try d.preview(rule(d).order, market: start))
        XCTAssertThrowsError(try d.configure(.init(single: 0), at: start.now))
    }

    func testReviewTriggerDoesNotReserveFundsAndExpiresWhenQuoteChanges() throws {
        var d = sample()
        try d.arm(rule(d, automatic: false), market: start)
        d.observe(.sample(step: 1))
        XCTAssertTrue(d.armed)
        d.observe(.sample(step: 2))
        let draft = try XCTUnwrap(d.draft)
        XCTAssertNotNil(draft.rule)
        XCTAssertEqual(d.book.cash, 20000)
        XCTAssertFalse(d.armed)
        XCTAssertThrowsError(try d.confirm(draft, market: .sample(step: 3)))
        XCTAssertTrue(d.book.orders.isEmpty)
    }

    func testOneShotAutomaticEntryNeedsAnotherTickAndDoesNotSellSameDayShares() throws {
        var d = sample()
        try d.arm(rule(d), market: start)
        d.observe(.sample(step: 2))
        XCTAssertEqual(d.book.cash, 18000)
        XCTAssertEqual(d.book.positions["600000"]?.total, 800)
        XCTAssertEqual(d.working?.filled, 0)
        d.observe(.sample(step: 2))
        XCTAssertEqual(d.book.orders.count, 1)
        XCTAssertThrowsError(try d.fill(d.book.orders[0], shares: 100, market: start))
        d.observe(.sample(step: 3))
        XCTAssertFalse(d.armed)
        XCTAssertEqual(d.book.positions["600000"], .init(total: 1000, sellable: 500))
        d.observe(.sample(step: 6))
        XCTAssertEqual(d.book.orders.count, 1)
    }

    func testStopGapDoesNotInventFillAndCancelRestoresFrozenShares() throws {
        var d = sample()
        try d.arm(rule(d, side: .sell), market: start)
        d.observe(.sample(step: 2))
        d.observe(.sample(step: 3))
        XCTAssertEqual(d.working?.remaining, 200)
        XCTAssertEqual(d.book.cash, 20000)
        XCTAssertEqual(d.book.positions["600000"]?.sellable, 300)
        d.stop(at: start.now, reason: "stop")
        d.stop(at: start.now, reason: "stop again")
        XCTAssertEqual(d.book.positions["600000"]?.sellable, 500)
        d.observe(.sample(step: 6))
        XCTAssertEqual(d.committed, 0)
        XCTAssertEqual(d.book.cash, 20000)
    }

    func testUpperTriggerAndConflictingBounds() throws {
        var d = sample()
        XCTAssertThrowsError(try d.arm(rule(d, low: nil, high: nil), market: start))
        XCTAssertThrowsError(try d.arm(rule(d, low: 11), market: start))
        try d.arm(rule(d, side: .sell, limit: "10.80", low: nil), market: start)
        XCTAssertThrowsError(try d.arm(rule(d), market: start))
        d.observe(.sample(step: 5))
        d.observe(.sample(step: 6))
        XCTAssertEqual(d.book.cash, 22160)
        XCTAssertEqual(d.book.positions["600000"], .init(total: 600, sellable: 300))
    }

    private func market(at stamp: String = "20260605103000", age: Double = 0, cached: Bool = false,
                        online: Bool = true, quantity: Decimal = 100, price: Decimal = 10) -> TradingMarket {
        let now = QuoteClock.compact(stamp, market: .a)!
        let id = SymbolID(code: "600000", market: .a)
        let q = Quote(symbol: id, name: "", price: price, prevClose: 10, open: nil, high: nil, low: nil,
                      volume: quantity, currency: .cny, timestamp: now.addingTimeInterval(-age), isClosed: false)
        let input = PortfolioInputs(holdings: [Holding(symbol: id, name: "", quantity: 100, costPrice: 10)],
                                    watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let snap = PortfolioService.assemble(input, updates: cached ? [:] : [id: q], cached: cached ? [id: q] : [:],
                                             converter: .empty, now: now)
        return TradingMarket(snapshot: snap, now: now, clock: MarketClock(), online: online)
    }

    func testStaleFutureSuspendedClosedAndOfflineTicksFailClosed() throws {
        let csv = Data(BrokerSimulation.example(.cms).utf8)
        let book = try BrokerSimulation(csv: csv, broker: .cms, now: start.now)
        for invalid in [market(age: 31), market(age: -1), market(cached: true), market(online: false),
                        market(quantity: 0), market(at: "20260605120000"), market(at: "20260605150000"),
                        market(at: "20260606110000"), market(at: "20260608103000"), market(at: "20260605103100")] {
            var d = TradingDesk(book: book)
            try d.arm(rule(d), market: market())
            d.observe(invalid)
            XCTAssertFalse(d.armed)
            XCTAssertTrue(d.book.orders.isEmpty)
        }
        var d = TradingDesk(book: book)
        try d.arm(rule(d), market: market())
        d.observe(market(at: "20260605103005", price: 9))
        XCTAssertNotNil(d.working)
        d.observe(market(at: "20260605103006", cached: true))
        XCTAssertFalse(d.armed)
        XCTAssertEqual(d.book.cash, 20000)
        XCTAssertTrue(d.book.orders[0].cancelled)
        try d.configure(.init(weight: 40), at: start.now)
        XCTAssertThrowsError(try d.preview(rule(d).order, market: market())) // missing quote for the other holding
    }

    func testExposureCheckedAgainBeforeFillAndReservedCashNotDoubleCounted() throws {
        var d = sample()
        try d.configure(.init(weight: 33), at: start.now)
        let order = try rule(d).order
        try d.preview(order, market: start)
        try d.confirm(XCTUnwrap(d.draft), market: start)
        // 10,000 / 30,400 is within 33%. At 10.80 the same shares exceed the limit.
        XCTAssertThrowsError(try d.fill(order, shares: 200, market: .sample(step: 5)))
        XCTAssertEqual(d.book.cash, 18000)
        XCTAssertEqual(d.book.positions["600000"]?.total, 800)
        try d.fill(order, shares: 200, market: start)
        XCTAssertEqual(d.book.positions["600000"]?.total, 1000)

        var auto = sample()
        try auto.configure(.init(weight: 34), at: start.now)
        try auto.arm(rule(auto, limit: "11"), market: start)
        auto.observe(.sample(step: 2))
        XCTAssertNotNil(auto.working)
        auto.observe(.sample(step: 5))
        XCTAssertFalse(auto.armed)
        XCTAssertTrue(auto.book.orders[0].cancelled)
        XCTAssertEqual(auto.book.cash, 20000)
        XCTAssertEqual(auto.book.positions["600000"]?.total, 800)
    }
}
