import XCTest

#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif
#if canImport(GRDB)
import GRDB
#endif

struct ResearchFixture {
    let symbol = SymbolID(code: "600519", market: .a)
    let now = ISO8601DateFormatter().date(from: "2026-06-18T07:15:00Z")!
    var grid: ResearchCalendar { ResearchCalendar(market: .a, now: now, clock: MarketClock(), depth: 160) }
    var bars: [PriceBar] {
        let dates = grid.days.suffix(64)
        return dates.enumerated().map { i, day in
            let p = [52, 51.3, 50.05, 49.5, 50.75]
            let close: Double = i >= 59 ? p[i - 59] : 40 + Double(i) / 5
            return PriceBar(
                day: day, open: close - 0.2, high: close + 0.5, low: close - 0.5, close: close,
                volume: i == 63 ? 200 : 100)
        }
    }
    func parse(_ type: ResearchFile, _ lines: String) throws -> ResearchImport {
        try type.parse(Data((type.header + "\n" + lines).utf8), symbol: symbol, calendar: grid, now: now)
    }
    var trades: String {
        """
        a,600519,2026-06-18,14:31:01,s,50,16000,sell
        a,600519,2026-06-18,14:30:01,b,50,24000,buy
        a,600519,2026-06-18,14:31:01,s,50,16000,sell
        a,600519,2026-06-18,14:32:01,u,50,12000,unknown
        a,600519,2026-06-18,14:33:01,s1,50,19000,sell
        a,600519,2026-06-18,14:33:02,s2,50,15200,sell
        a,600519,2026-06-18,14:33:03,b2,50,10000,buy
        """
    }
    var reports: String {
        """
        a,600519,2026-06-17,private-source,positive,67.34,CNY
        a,600519,2026-06-01,private-source,neutral,54.20,CNY
        a,600519,2026-05-30,second,negative,48,CNY
        a,600519,2026-01-01,outdated,positive,123,CNY
        """
    }
    func sample() throws -> ResearchBook {
        var book = ResearchBook(scope: Portfolio.defaultID, symbol: symbol)
        book.apply(.bars(bars))
        book.apply(try parse(.prints, trades))
        book.apply(try parse(.reports, reports))
        book.rebuild(calendar: grid, sessions: [])
        return book
    }
}

final class ResearchTests: XCTestCase {
    private let f = ResearchFixture()
    func testCloseCutoffHolidayWeekAndNoLookAhead() throws {
        let early = ResearchCalendar(market: .a, now: f.now.addingTimeInterval(-1), clock: MarketClock())
        XCTAssertEqual(early.last, "2026-06-17")
        XCTAssertNil(early.weekEnding("2026-06-17"))
        let grid = f.grid
        XCTAssertEqual(grid.weekEnding("2026-06-18")?.days.count, 4)
        let prices = f.bars
        let series = ResearchSeries(rows: prices, calendar: grid, through: "2026-06-18")
        let bar = try XCTUnwrap(series.weekly.last?.bar)
        XCTAssertEqual(bar.close, 50.75)
        XCTAssertEqual(bar.high, 51.8)
        XCTAssertEqual(bar.low, 49)
        XCTAssertEqual(bar.open, prices[60].open)
        XCTAssertEqual(bar.volume, 500)
        XCTAssertEqual(try XCTUnwrap(series.dailyStats.change), 50.75 / 49.5 - 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(series.weeklyStats.change), 50.75 / 52 - 1, accuracy: 1e-9)
        XCTAssertEqual(series.dailyStats.relativeVolume, 2)
        let past = ResearchSeries(rows: prices, calendar: grid, through: "2026-06-17")
        XCTAssertEqual(past.daily.last?.bar?.close, 49.5)
        XCTAssertEqual(past.weekly.last?.bar?.close, 52)
        XCTAssertEqual(past.dailyStats.relativeVolume, 1)
        let card = try XCTUnwrap(f.sample().latest)
        XCTAssertTrue(card.signals.contains(.mismatch))
    }

    func testMissingDayBreaksRollingAndWeeklyButVolumeDoesNotBreakPrice() throws {
        var prices = f.bars
        prices.remove(at: 62)
        let s = ResearchSeries(rows: prices, calendar: f.grid, through: "2026-06-18")
        XCTAssertEqual(s.dailyStats.count, 1)
        XCTAssertEqual(s.received, 3)
        XCTAssertEqual(s.expected, 4)
        XCTAssertNil(s.dailyStats.change)
        XCTAssertNil(s.dailyStats.ma5)
        XCTAssertNil(s.weekly.last?.bar)
        prices.insert(PriceBar(day: "2026-06-17", open: 49, high: 50, low: 49, close: 49.5, volume: nil), at: 62)
        let complete = ResearchSeries(rows: prices, calendar: f.grid, through: "2026-06-18")
        XCTAssertNotNil(complete.dailyStats.change)
        XCTAssertNil(complete.dailyStats.relativeVolume)
        XCTAssertNotNil(complete.weekly.last?.bar)
        XCTAssertNil(complete.weekly.last?.bar?.volume)
    }

    func testEarlyCloseAndUnverifiedDates() {
        for (market, stamp, day) in [
            (Market.us, "2026-11-27T18:15:00Z", "2026-11-27"), (.hk, "2026-12-24T04:15:00Z", "2026-12-24"),
        ] {
            let date = ISO8601DateFormatter().date(from: stamp)!
            XCTAssertEqual(ResearchCalendar(market: market, now: date, clock: MarketClock()).last, day)
            XCTAssertNotEqual(
                ResearchCalendar(market: market, now: date.addingTimeInterval(-60), clock: MarketClock()).last, day)
        }
        let d = ISO8601DateFormatter().date(from: "2027-03-12T08:00:00Z")!
        let unknown = ResearchCalendar(market: .a, now: d, clock: MarketClock())
        XCTAssertTrue(unknown.uncertain.contains("2027-03-12"))
    }

    func testPricingAndCompoundSecurityFX() throws {
        XCTAssertEqual(
            StatementPricing.value(kind: .fund, units: "250", quote: "1.23456", accrued: ""),
            Decimal(string: "308.64"))
        XCTAssertEqual(StatementPricing.value(kind: .bond, units: "2000", quote: "98", accrued: "1.5"), 1990)
        XCTAssertNil(StatementPricing.value(kind: .bond, units: "2000", quote: "98", accrued: "-1"))
        XCTAssertNil(StatementPricing.value(kind: .cash, units: "100", quote: "1", accrued: "0"))
        let symbol = SymbolID(code: "AAPL", market: .us)
        let h = Holding(symbol: symbol, name: "test", quantity: 5, costPrice: 40)
        let q = Quote(
            symbol: symbol, name: "test", price: 40, prevClose: 40, open: nil, high: nil, low: nil, volume: nil,
            currency: .usd, timestamp: f.now, isClosed: true)
        let pos = HoldingPosition(
            holding: h, quote: q, marketValue: 200, pnl: 0, pnlPct: 0, todayPnL: 0, baseMarketValue: 1400,
            baseTodayPnL: 0, basePnL: 0)
        var snap = PortfolioSnapshot(
            baseCurrency: .cny, totalAssets: 1400, totalCost: 1400, todayPnL: 0, todayPnLPct: 0, allTimePnL: 0,
            allTimePnLPct: 0, positions: [pos], allQuotes: [symbol: q], asOf: f.now)
        func scenario() -> AssetScenario? {
            AssetScenario(snapshot: snap, symbol: symbol, currency: .usd, pricePercent: -10, fxPercent: 10)
        }
        XCTAssertEqual(scenario()?.combined, -14)
        snap.staleFX = true
        XCTAssertNil(scenario())
    }

    func testFollowUpCannotLeakIntoPriorOrCrossAGap() throws {
        var book = try f.sample()
        let day = "2026-06-12"
        let original = book.cards.first { $0.day == day }
        XCTAssertEqual(
            try XCTUnwrap(book.followUp(from: day, sessions: 1, calendar: f.grid)), 51.3 / 52 - 1, accuracy: 1e-10)
        XCTAssertNil(book.followUp(from: day, sessions: 5, calendar: f.grid))
        book.rows.removeAll { $0.day == "2026-06-15" }
        book.rebuild(calendar: f.grid, sessions: [])
        XCTAssertEqual(original, book.cards.first { $0.day == day })
        XCTAssertNil(book.followUp(from: day, sessions: 4, calendar: f.grid))
    }

    func testIndicatorWarmupsAndDegenerateInputs() throws {
        let flat = PriceBar(day: "2026-06-18", open: 100, high: 100, low: 100, close: 100, volume: 0)
        let neutral = TrendMetrics(Array(repeating: flat, count: 64))
        XCTAssertNil(flat.location)
        XCTAssertNil(neutral.k)
        XCTAssertNil(neutral.rsi)
        XCTAssertNil(neutral.relativeVolume)
        XCTAssertEqual(neutral.atr, 0)
        XCTAssertEqual(neutral.upper, 100)
        XCTAssertEqual(neutral.lower, 100)
        let up = (1...60).map { n in
            PriceBar(day: flat.day, open: Double(n), high: Double(n) + 1, low: Double(n), close: Double(n), volume: 1)
        }
        XCTAssertNil(TrendMetrics(Array(up.prefix(33))).signal)
        let stats = TrendMetrics(up)
        XCTAssertEqual(stats.ma60, 30.5)
        XCTAssertEqual(stats.ema12, 54.5)
        XCTAssertEqual(stats.macd, 7)
        XCTAssertEqual(stats.signal, 7)
        XCTAssertEqual(stats.rsi, 100)
        XCTAssertEqual(stats.atr, 2)
        XCTAssertNotNil(stats.j)
        XCTAssertNil(TrendMetrics(up, comparableVolume: false).relativeVolume)
    }

    func testDailyCSVValidation() throws {
        let good = "a,600519,2026-06-18,5,6,4,6,"
        XCTAssertEqual(try f.parse(.bars, good).count, 1)
        for invalid in [
            good + "\n" + good, good + "-1", good + "nan", good + ",",
            good.replacingOccurrences(of: ",5,", with: ",8,"),
            good.replacingOccurrences(of: "600519", with: "600000"),
            good.replacingOccurrences(of: "06-18", with: "06-20"),
            good.replacingOccurrences(of: "06-18", with: "06-14"),
        ] {
            XCTAssertThrowsError(try f.parse(.bars, invalid))
        }
    }

    func testYahooAdjustmentsAndMarketIdentity() throws {
        let timestamp = Int(f.now.timeIntervalSince1970)
        let body = """
            {"chart":{"result":[{"meta":{"dataGranularity":"1d","symbol":"600519.SS","currency":"CNY"},
            "timestamp":[\(timestamp-86400),\(timestamp),\(timestamp+86400)],"indicators":{
            "quote":[{"open":[10,6,8],"high":[14,8,9],"low":[8,5,7],"close":[12,7,8],"volume":[123,null,123]}],
            "adjclose":[{"adjclose":[6,7,8]}]}}]}}
            """
        func decode(_ text: String) throws -> [PriceBar] {
            try YahooHistory.decode(Data(text.utf8), symbol: f.symbol, calendar: f.grid)
        }
        let prices = try decode(body)
        XCTAssertEqual(prices.count, 2)
        XCTAssertEqual(prices[0], PriceBar(day: "2026-06-17", open: 5, high: 7, low: 4, close: 6, volume: 123))
        XCTAssertNil(prices[1].volume)
        for field in ["CNY", "600519.SS", "1d", "adjclose"] {
            XCTAssertThrowsError(try decode(body.replacingOccurrences(of: field, with: "wrong")))
        }
        XCTAssertThrowsError(try decode(body.replacingOccurrences(of: "6,7,8", with: "6,7")))
    }

    func testThresholdSensitivityAndUnknownSides() throws {
        let tape = try XCTUnwrap(f.sample().tape)
        XCTAssertEqual(tape.trades.count, 6)
        XCTAssertEqual(tape.trades.first?.time, "14:30:01")
        let flow = tape.flow(minimum: 500_000)
        XCTAssertEqual(flow.net, -810_000)
        XCTAssertEqual(flow.sign, -1)
        XCTAssertEqual(flow.unknown, 600_000)
        XCTAssertEqual(try XCTUnwrap(flow.coverage), 421 / 481.0, accuracy: 1e-9)
        XCTAssertEqual(tape.flow(minimum: 1_000_000).sign, 1)
        XCTAssertNil(tape.flow(minimum: 2_000_000).coverage)
        let sample = TradeSample(
            day: tape.day,
            trades: [
                TradePrint(seconds: 1, price: 100, shares: 10, side: .sell),
                TradePrint(seconds: 2, price: 100, shares: 10, side: .unknown),
            ])
        XCTAssertNil(sample.flow(minimum: 100).sign)
        for wrong in [
            "a,600519,2026-06-18,14:31:01,s,40,16000,sell", "a,600519,2026-06-17,14:31:01,t,40,16000,sell",
            "a,600519,2026-06-18,24:31:01,t,40,16000,sell", "a,600519,2026-06-18,14:31:01,t,40,2,N/A",
        ] {
            XCTAssertThrowsError(try f.parse(.prints, f.trades + "\n" + wrong))
        }
    }

    func testAnalystWindowAndEvidencePrivacy() throws {
        let book = try f.sample()
        let c = ResearchConsensus(book.papers, through: "2026-06-18")
        XCTAssertEqual(c.latest.count, 2)
        XCTAssertEqual(c.positive, 1)
        XCTAssertEqual(c.negative, 1)
        XCTAssertEqual(c.upgrades, 1)
        XCTAssertEqual(try XCTUnwrap(c.median), 57.67, accuracy: 1e-8)
        XCTAssertEqual(ResearchConsensus(book.papers, through: "2026-06-10").positive, 0)
        XCTAssertThrowsError(try f.parse(.reports, f.reports.replacingOccurrences(of: "CNY", with: "USD")))
        let card = try XCTUnwrap(book.latest)
        let evidence = ResearchEvidence(card, symbol: f.symbol, question: .consensus)
        let input = InsightRequest(research: evidence, chinese: false)
        XCTAssertEqual(input.facts.count, 1)
        XCTAssertThrowsError(try input.interpret("F1|主力正在吸筹"))
        XCTAssertThrowsError(try input.interpret("F1|CHECK 10%"))
        XCTAssertThrowsError(try input.interpret("F2|WHY"))
        XCTAssertEqual(try input.interpret("F1|WHY\nF1|CHECK").count, 1)
        XCTAssertThrowsError(try input.selecting([], focus: .verify).interpret("F1|CHECK"))
        for api in RemoteAPI.allCases {
            let profile = try RemoteProfile(
                api: api, address: "https://fixture.invalid", model: "demo", key: "test-secret")
            let body = try XCTUnwrap(RemoteAnalysisClient().makeRequest(profile: profile, input: input).httpBody)
            let payload = String(decoding: body, as: UTF8.self)
            for word in ["private-source", "600519", "2026-", "67.34", "test-secret", Portfolio.defaultID.uuidString]
            {
                XCTAssertFalse(payload.contains(word))
            }
        }
    }

    func testStatementExposureUsesCompoundShockAndOnlyOneDenominator() throws {
        let id = Portfolio.defaultID
        let line = CashLine(
            id: "a", day: "2026-06-18", action: .balance, amount: 100, equity: 1000,
            fx: HistoricRate(base: .cny, value: 7), classes: [.stock: 900])
        let book = try CashLedger(account: id, currency: .usd).adding([line])
        func result(_ ledger: CashLedger) -> StatementScenario? {
            StatementScenario(
                report: AssetReport(account: id, base: .cny, ledgers: [ledger]), kind: .stock, currency: .usd,
                pricePercent: -10, fxPercent: 10)
        }
        let x = try XCTUnwrap(result(book))
        XCTAssertEqual(x.impact, 7)
        XCTAssertEqual(x.total, 7000)
        XCTAssertEqual(x.exposure, 6300)
        XCTAssertNil(result(try book.annotating(line, fx: nil, classes: line.classes)))
    }
}

#if canImport(GRDB)
private actor TestHistoricalFeed: ResearchFeed {
    var calls = 0
    let bars: [PriceBar]
    init(_ bars: [PriceBar]) { self.bars = bars }
    func fetch(_ source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) async throws -> FeedBatch {
        calls += 1
        return FeedBatch(.bars(bars))
    }
}
final class ResearchDatabaseTests: XCTestCase {
    func testWatchBriefFollowsPortfolioPlanAndCloseDate() async throws {
        let f = ResearchFixture()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        let pool = try DatabasePool(path: path.appendingPathComponent("watch.sqlite").path)
        defer { try? pool.close() }
        try Migrations.register(pool)
        let repo = PortfolioRepository(dbPool: pool)
        let clock = MarketClock()
        var plan = try f.sample()
        plan.automatic = true
        var saved = try await repo.saveResearch(plan)
        let visible = try await repo.watchReports(scope: plan.scope, now: f.now, clock: clock)
        XCTAssertEqual(visible.map(\.symbol), [f.symbol])
        XCTAssertTrue(visible[0].important && visible[0].complete)
        XCTAssertNotNil(visible[0].levels)
        let combined = try await repo.watchReports(scope: nil, now: f.now, clock: clock)
        XCTAssertTrue(combined.isEmpty)
        let stale = try await repo.watchReports(scope: plan.scope, now: f.now.addingTimeInterval(5 * 86400), clock: clock)
        XCTAssertFalse(stale[0].important || stale[0].complete)
        XCTAssertNil(stale[0].levels)
        saved.automatic = false
        _ = try await repo.saveResearch(saved)
        let paused = try await repo.watchReports(scope: plan.scope, now: f.now, clock: clock)
        XCTAssertTrue(paused.isEmpty)
    }

    func testUpgradeAutomationRepairPrivacyAndStaleSave() async throws {
        let f = ResearchFixture()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        let pool = try DatabasePool(path: path.appendingPathComponent("v11.sqlite").path)
        defer { try? pool.close() }
        try Migrations.migrations().migrate(pool, upTo: "v11_asset_classes")
        try Migrations.register(pool)
        let repo = PortfolioRepository(dbPool: pool)
        let runner = ResearchRunner(repository: repo, clock: MarketClock())
        var book = ResearchBook(scope: Portfolio.defaultID, symbol: f.symbol)
        book.automatic = true
        book.online = true
        book.notify = true
        let original = try await repo.saveResearch(book)
        let provider = TestHistoricalFeed(f.bars)
        let first = try await runner.run(book.id, now: f.now, online: true, provider: provider)
        XCTAssertTrue(first)
        let second = try await runner.run(book.id, now: f.now, online: true, provider: provider)
        XCTAssertFalse(second)
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
        let fetched = try await repo.research(book.id)
        var stored = try XCTUnwrap(fetched)
        XCTAssertTrue(stored.yahoo)
        XCTAssertEqual(stored.cards.filter { $0.cadence == .daily }.count, 21)
        XCTAssertTrue(stored.cards.contains { $0.cadence == .weekly && $0.complete })
        try await repo.recordSessions([
            SessionReturn(
                portfolioID: Portfolio.defaultID, market: .a, day: "2026-06-18", profit: 100, capital: 1000,
                benchmarks: [:])
        ])
        let third = try await runner.run(book.id, now: f.now, online: false, provider: provider)
        XCTAssertFalse(third)
        let fixed = try await repo.research(book.id)
        XCTAssertEqual(fixed?.latest?.revision, 2)
        XCTAssertEqual(fixed?.latest?.signals.count, (stored.latest?.signals.count ?? 0) + 1)
        stored.apply(try f.parse(.reports, f.reports))
        do {
            _ = try await repo.saveResearch(stored)
            XCTFail("stale update")
        } catch StoreError.changed {}
        let store = BackupStore(dbPool: pool)
        let data = try store.export(version: "2.5.0")
        XCTAssertFalse(String(decoding: try BackupCodec.encode(data), as: UTF8.self).contains("600519"))
        try store.restore(data, merge: false)
        let cleared = try await repo.researchKeys(automaticOnly: false)
        XCTAssertTrue(cleared.isEmpty)
        do {
            _ = try await repo.saveResearch(original)
            XCTFail("stale restore")
        } catch StoreError.changed {}
    }
}
#endif
