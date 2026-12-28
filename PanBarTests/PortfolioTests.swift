import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private let fx = CurrencyConverter(usdcny: 7, hkdcny: 0.875)
private let us = Holding(symbol: apple, name: "Apple", quantity: 2, costPrice: 100)
private let cn = Holding(symbol: mainland, name: "A", quantity: 10, costPrice: 10)
private let prices = [apple: quote(apple), mainland: quote(mainland, price: 12, previous: 11)]

final class ValuationTests: XCTestCase {
    private let input = PortfolioInputs(holdings: [us, cn], watchlist: [], alertSymbols: [], baseCurrency: .cny)

    func testTotal() {
        let result = PortfolioService.assemble(input, updates: prices, cached: [:], converter: fx)
        XCTAssertEqual(result.totalAssets, 1800)
        XCTAssertEqual(result.totalCost, 1500)
        XCTAssertEqual(result.allTimePnL, 300)
        XCTAssertEqual(result.todayPnL, 80)
        XCTAssertEqual(result.allTimePnLPct, 0.2, accuracy: 0.00001)
        XCTAssertTrue(result.hasCompleteValuation)
    }

    func testMissingExchangeRate() {
        let result = PortfolioService.assemble(input, updates: prices, cached: [:], converter: .empty)
        XCTAssertFalse(result.hasCompleteValuation)
        XCTAssertEqual(result.missingCurrencies, [.usd])
        XCTAssertNil(result.positions.first?.baseMarketValue)
        XCTAssertNil(DailyValue(result))
    }

    func testMissingPrice() {
        let result = PortfolioService.assemble(input, updates: [apple: quote(apple)], cached: [:], converter: fx)
        XCTAssertEqual(result.missingSymbols, [mainland])
        XCTAssertFalse(result.hasCompleteValuation)
        XCTAssertNil(result.positions.last?.basePnL)
    }

    func testOneCached() {
        let result = PortfolioService.assemble(input, updates: [apple: quote(apple)], cached: prices, converter: fx)
        XCTAssertTrue(result.hasEstimate)
        XCTAssertTrue(result.hasCompleteValuation)
        XCTAssertEqual(result.cachedSymbols, [mainland])
        XCTAssertEqual(result.totalAssets, 1800)
        XCTAssertNil(result.freshQuotes[mainland])
        XCTAssertNil(DailyValue(result))
    }

    func testMalformedQuoteKeepsCache() {
        let result = PortfolioService.assemble(input, updates: [apple: quote(apple, price: 0)], cached: prices, converter: fx)
        XCTAssertEqual(result.totalAssets, 1800)
        XCTAssertTrue(result.freshQuotes.isEmpty)
    }

    func testOlderResultCannotReplaceNewerQuote() {
        let old = quote(apple, price: 1, at: .distantPast)
        let result = PortfolioService.assemble(input, updates: [apple: old], cached: prices, converter: fx)
        XCTAssertEqual(result.totalAssets, 1800)
        XCTAssertTrue(result.freshQuotes.isEmpty)
    }

    func testRemovedStockDropsFromCache() {
        let result = PortfolioService.assemble(input, updates: prices, cached: [microsoft: quote(microsoft)], converter: fx)
        XCTAssertNil(result.allQuotes[microsoft])
    }

    func testAlertWithoutHoldingOrWatchItem() {
        let alerts = PortfolioInputs(holdings: [], watchlist: [], alertSymbols: [apple], baseCurrency: .cny)
        let result = PortfolioService.assemble(alerts, updates: prices, cached: [:], converter: fx)
        XCTAssertEqual(result.freshSymbols, [apple])
        XCTAssertTrue(result.positions.isEmpty)
        XCTAssertNil(DailyValue(result))
    }

    func testDuplicateHoldingAggregatesOncePerLot() {
        var lots = input
        lots.holdings.append(Holding(symbol: apple, name: "Lot B", quantity: 1, costPrice: 110))
        lots.watchlist = [WatchItem(symbol: apple, name: "Apple")]
        lots.alertSymbols = [apple]
        let result = PortfolioService.assemble(lots, updates: prices, cached: [:], converter: fx)
        XCTAssertEqual(result.totalAssets, 2640)
        XCTAssertEqual(result.allTimePnL, 370)
        XCTAssertEqual(result.positions.count, 3)
        XCTAssertEqual(lots.symbols.count, 2)
    }

    func testDailyScope() throws {
        var scope = input
        scope.portfolio = Portfolio(name: "A", baseCurrency: .cny)
        let now = Date(timeIntervalSince1970: 3600)
        let current = [apple: quote(apple, at: now), mainland: quote(mainland, price: 12, previous: 11, at: now)]
        let snap = PortfolioService.assemble(scope, updates: current, cached: [:], converter: fx, now: now, openMarkets: [.us, .a])
        let point = try XCTUnwrap(DailyValue(snap, zone: TimeZone(secondsFromGMT: 0)!))
        XCTAssertEqual(point.day, "1970-01-01")
        XCTAssertEqual(point.account, scope.portfolio?.id)
        XCTAssertEqual(point.value, 1800)
    }

    func testStaleFXCannotEnterHistory() {
        let rate = FXRate(from: .usd, to: .cny, rate: 7, asOf: .distantPast)
        let converter = CurrencyConverter(fromCache: ["USDCNY": rate])
        let snap = PortfolioService.assemble(input, updates: prices, cached: [:], converter: converter)
        XCTAssertTrue(snap.staleFX)
        XCTAssertNil(DailyValue(snap))
    }

    func testDelayedWhileOpen() {
        let now = Date()
        let late = [apple: quote(apple, at: now.addingTimeInterval(-301)), mainland: quote(mainland, at: now)]
        let snap = PortfolioService.assemble(input, updates: late, cached: [:], converter: fx, now: now, openMarkets: [.us, .a])
        XCTAssertTrue(snap.hasEstimate)
        XCTAssertEqual(snap.delayedSymbols, [apple])
        XCTAssertNil(DailyValue(snap))
    }

    func testCloseIsNotDelayedWhenMarketIsClosed() {
        let now = ISO8601DateFormatter().date(from: "2026-06-05T21:00:00Z")!
        let late = [apple: quote(apple, at: now.addingTimeInterval(-3600)),
                    mainland: quote(mainland, at: MarketClock().referenceClose(.a, at: now))]
        let snap = PortfolioService.assemble(input, updates: late, cached: [:], converter: fx, now: now, openMarkets: [])
        XCTAssertFalse(snap.hasEstimate)
    }

    func testNoHoldings() {
        let snap = PortfolioService.computeSnapshotSync(holdings: [], quotes: [:], converter: .empty, baseCurrency: .cny)
        XCTAssertEqual(snap.todayPnLPct, 0)
        XCTAssertEqual(snap.allTimePnLPct, 0)
        XCTAssertFalse(snap.isPartial)
    }
}

final class CurrencyTests: XCTestCase {
    func testIdentityNeedsNoRate() { XCTAssertEqual(CurrencyConverter.empty.convert(12, from: .usd, to: .usd), 12) }
    func testDollarYuan() { XCTAssertEqual(fx.convert(25, from: .usd, to: .cny), 175) }
    func testHKYuan() { XCTAssertEqual(fx.convert(8, from: .hkd, to: .cny), 7) }
    func testYuanDollar() { XCTAssertEqual(fx.convert(70, from: .cny, to: .usd), 10) }
    func testYuanHK() { XCTAssertEqual(fx.convert(70, from: .cny, to: .hkd), 80) }
    func testDollarHK() { XCTAssertEqual(fx.convert(1, from: .usd, to: .hkd), 8) }
    func testHKDollar() { XCTAssertEqual(fx.convert(8, from: .hkd, to: .usd), 1) }
    func testLoss() { XCTAssertEqual(fx.convert(-100, from: .usd, to: .cny), -700) }
    func testMissingCross() { XCTAssertNil(CurrencyConverter(usdcny: 7, hkdcny: nil).convert(1, from: .usd, to: .hkd)) }
    func testZeroRate() { XCTAssertNil(CurrencyConverter(usdcny: 0, hkdcny: 1).convert(1, from: .usd, to: .cny)) }
    func testNegativeRate() { XCTAssertNil(CurrencyConverter(usdcny: 1, hkdcny: -1).convert(1, from: .cny, to: .hkd)) }
}

final class TradeTests: XCTestCase {
    private func apply(_ kind: Trade.Kind, qty: Decimal = 1, price: Decimal = 130, fee: Decimal = 0) throws -> (Holding, Trade) {
        var holding = us
        var trade = Trade(date: Date(), account: us.account, holdingID: us.id, symbol: apple,
                          kind: kind, quantity: qty, price: price, fee: fee)
        try trade.apply(to: &holding)
        return (holding, trade)
    }

    func testWeightedCost() throws {
        let (holding, _) = try apply(.buy, price: 128, fee: 2)
        XCTAssertEqual(holding.quantity, 3)
        XCTAssertEqual(holding.costPrice, 110)
    }
    func testPartialSale() throws {
        let (holding, sale) = try apply(.sell, fee: 1)
        XCTAssertEqual(holding.quantity, 1)
        XCTAssertEqual(holding.costPrice, 100)
        XCTAssertEqual(sale.realized, 29)
    }
    func testCloseAtLoss() throws {
        let (holding, sale) = try apply(.sell, qty: 2, price: 80, fee: 2)
        XCTAssertEqual(holding.quantity, 0)
        XCTAssertEqual(sale.realized, -42)
    }
    func testDividend() throws {
        let (holding, item) = try apply(.dividend, price: 5, fee: 1)
        XCTAssertEqual(holding, us)
        XCTAssertEqual(item.realized, 4)
    }
    func testSplit() throws {
        let (holding, _) = try apply(.split, qty: 4)
        XCTAssertEqual(holding.quantity, 8)
        XCTAssertEqual(holding.costPrice, 25)
    }
    func testReverseSplit() throws {
        let (holding, _) = try apply(.split, qty: 0.5)
        XCTAssertEqual(holding.quantity, 1)
        XCTAssertEqual(holding.costPrice, 200)
    }
    func testOversell() { XCTAssertThrowsError(try apply(.sell, qty: 3)) }
    func testZeroPrice() { XCTAssertThrowsError(try apply(.buy, price: 0)) }
    func testZeroRatio() { XCTAssertThrowsError(try apply(.split, qty: 0)) }
    func testNegativeFee() { XCTAssertThrowsError(try apply(.buy, fee: -1)) }
    func testLegacyHolding() throws {
        let old = try JSONDecoder().decode(Holding.self, from: JSONEncoder().encode(us))
        XCTAssertEqual(old.account, Portfolio.defaultID)
    }
}

final class CSVTests: XCTestCase {
    private let header = "symbol,market,name,quantity,cost_price,currency,note\n"

    func testQuotesCommasAndNewlines() throws {
        var item = us
        item.name = "Apple, Inc."
        item.note = "第一行\n含有\"引号\", 备注\r\n尾行"
        item.portfolioID = UUID()
        let text = CSVPortfolioIO.exportHoldings([item, cn])
        let rows = try CSVPortfolioIO.importHoldings(text)
        XCTAssertEqual(rows.first?.note, item.note)
        XCTAssertEqual(rows.first?.name, item.name)
        XCTAssertEqual(rows.first?.portfolioID, item.portfolioID)
        XCTAssertEqual(rows.count, 2)
    }

    func testLegacyBOM() throws {
        let rows = try CSVPortfolioIO.importHoldings("\u{feff}" + header + "aapl,us,A,2,120.42,USD,")
        XCTAssertEqual(rows.first?.symbol, apple)
        XCTAssertEqual(rows.first?.costPrice, 120.42)
    }

    func testWatchlistRoundTrip() throws {
        let w = WatchItem(symbol: apple, name: "A,\"B\"", order: 3)
        let result = try CSVPortfolioIO.importWatchlist(CSVPortfolioIO.exportWatchlist([w]))
        XCTAssertEqual(result.first?.order, 3)
        XCTAssertEqual(result.first?.name, w.name)
    }

    func testTruncatedRow() { XCTAssertThrowsError(try CSVPortfolioIO.importHoldings(header + "AAPL,us,A")) }
    func testMalformedDecimal() { XCTAssertThrowsError(try CSVPortfolioIO.importHoldings(header + "AAPL,us,A,2x,1,USD,")) }
    func testWrongCurrency() { XCTAssertThrowsError(try CSVPortfolioIO.importHoldings(header + "AAPL,us,A,1,1,CNY,")) }
    func testNegativeQuantity() { XCTAssertThrowsError(try CSVPortfolioIO.importHoldings(header + "AAPL,us,A,-1,1,USD,")) }
    func testBrokenQuotes() { XCTAssertThrowsError(try CSVPortfolioIO.importHoldings(header + "AAPL,us,A,1,1,USD,\"oops")) }
    func testHeaderRequired() { XCTAssertThrowsError(try CSVPortfolioIO.importWatchlist("aapl,us,A\nnvda,us,N")) }
    func testWrongFile() { XCTAssertThrowsError(try CSVPortfolioIO.importWatchlist(header + "AAPL,us,A,2,1,USD,")) }
}

final class FXProviderTests: XCTestCase {
    func testStringPrice() throws {
        let data = Data(#"{"data":{"f43":"7.0523"}}"#.utf8)
        let rate = try EastMoneyFXProvider().parse(data, from: .usd, to: .cny)
        XCTAssertEqual(rate?.rate, Decimal(string: "7.0523"))
    }

    func testMalformedRateIsUnavailable() throws {
        for raw in ["false", "0", "-1", "null", "\"-\""] {
            let data = Data("{\"data\":{\"f43\":\(raw)}}".utf8)
            XCTAssertNil(try EastMoneyFXProvider().parse(data, from: .hkd, to: .cny))
        }
    }

    func testNoPairsMakesNoRequests() async throws {
        let result = try await EastMoneyFXProvider().fetch(pairs: [])
        XCTAssertTrue(result.isEmpty)
    }
}
