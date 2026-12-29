import XCTest

#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
import UserNotifications
#endif

private struct WatchRanker: ReviewRanker {
    let invalid: Bool
    func rank(_ request: InsightRequest, with model: LocalModel) async throws -> [InsightFinding] {
        try request.interpret(invalid ? "F1|WHY" : "F1|CHECK")
    }
}

final class WatchAssistantTests: XCTestCase {
    let clock = MarketClock()
    let zone = Market.a.timeZone
    let now = QuoteClock.compact("20260605100500", market: .a)!

    func testCalendarOptInWeekendsHolidaysMultipleSlotsAndNoReplay() throws {
        var settings = WatchSettings()
        XCTAssertTrue(settings.upcoming(after: now, zone: zone, clock: clock).isEmpty)
        settings.profit = WatchTimes(enabled: true, minutes: [900, 605, 600])
        settings.focus = WatchTimes(enabled: true, minutes: [900])
        let slots = settings.upcoming(after: now, zone: zone, clock: clock)
        XCTAssertEqual(slots.count, 18)
        XCTAssertEqual(slots[0].date, QuoteClock.compact("20260605150000", market: .a))
        XCTAssertEqual(slots[0].date, slots[1].date)
        XCTAssertNotEqual(slots[0].id, slots[1].id)
        XCTAssertEqual(Set(slots.map(\.id)).count, slots.count)
        XCTAssertTrue(slots.allSatisfy { $0.date > now })
        settings.days = .every
        XCTAssertEqual(settings.upcoming(after: now, zone: zone, clock: clock).count, 26)
        settings.days = .mainland
        let holiday = QuoteClock.compact("20260618160000", market: .a)!
        XCTAssertEqual(
            settings.upcoming(after: holiday, zone: zone, clock: clock).first?.date,
            QuoteClock.compact("20260622100000", market: .a))
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(WatchSettings.self, from: data), settings)
    }

    func testRejectsInvalidTimesThresholdAndEmptyMonitor() {
        var plan = WatchSettings()
        for bad in [[-1], [1440], [], [2, 2], [0, 3, 6, 7]] {
            plan.profit = WatchTimes(enabled: true, minutes: bad)
            XCTAssertFalse(plan.valid)
            XCTAssertTrue(plan.upcoming(after: now, zone: zone, clock: clock).isEmpty)
        }
        plan = WatchSettings()
        plan.monitoring = true
        plan.signals = false
        plan.risk = false
        XCTAssertFalse(plan.valid)
        plan.risk = true
        plan.drawdown = 0
        XCTAssertFalse(plan.valid)
    }

    func testDSTGapAndRepeatedHour() {
        var settings = WatchSettings()
        settings.days = .every
        settings.profit = WatchTimes(enabled: true, minutes: [150])
        let spring = QuoteClock.compact("20260308000100", market: .us)!
        let springSlots = settings.upcoming(after: spring, zone: Market.us.timeZone, clock: clock)
        XCTAssertEqual(springSlots.count, 6)
        XCTAssertEqual(springSlots.first?.date, QuoteClock.compact("20260309023000", market: .us))
        settings.profit.minutes = [90]
        let fall = QuoteClock.compact("20261101000100", market: .us)!
        let occurrences = settings.upcoming(after: fall, zone: Market.us.timeZone, clock: clock)
        XCTAssertEqual(occurrences.count, 7)
        XCTAssertEqual(occurrences.first?.date, ISO8601DateFormatter().date(from: "2026-11-01T05:30:00Z"))
    }

    private func snapshot(
        current: Decimal = 104, prior: Decimal = 100, at: Date? = nil,
        high: Decimal? = nil, watchOnly: Bool = false
    ) -> PortfolioSnapshot {
        let q = Quote(
            symbol: mainland, name: "Fixture", price: current, prevClose: prior, open: nil, high: high,
            low: nil, volume: nil, currency: .cny, timestamp: at ?? now, isClosed: false)
        let holding = Holding(symbol: mainland, name: "Fixture", quantity: 100, costPrice: 75)
        let input = PortfolioInputs(
            holdings: watchOnly ? [] : [holding],
            watchlist: [WatchItem(symbol: mainland, name: "Fixture")],
            alertSymbols: [], baseCurrency: .cny)
        return PortfolioService.assemble(
            input, updates: [mainland: q], cached: [:],
            converter: CurrencyConverter(fromCache: [:]), now: now, openMarkets: [.a])
    }

    func testReminderUsesVerifiedDayAttributionAndProtectsSensitiveFields() {
        var settings = WatchSettings()
        let profit = WatchReminder(topic: .profit, date: now)
        let focus = WatchReminder(topic: .focus, date: now)
        let sample = snapshot()
        func body(_ slot: WatchReminder, _ snap: PortfolioSnapshot, hidden: Bool = false) -> String {
            slot.content(settings: settings, snapshot: snap, privateMode: hidden, now: now, clock: clock)
        }
        XCTAssertEqual(body(profit, sample), L("watch.generic"))
        settings.details = true
        XCTAssertEqual(body(profit, sample, hidden: true), L("watch.generic"))
        XCTAssertTrue(body(profit, sample).contains("400.00"))
        XCTAssertTrue(body(focus, sample).contains("600519"))
        XCTAssertFalse(body(focus, sample, hidden: true).contains("600519"))
        var missingFX = sample
        missingFX.staleFX = true
        XCTAssertEqual(body(profit, missingFX), L("watch.incomplete"))
        let stale = snapshot(at: now.addingTimeInterval(-50))
        XCTAssertEqual(body(profit, stale), L("watch.incomplete"))
        XCTAssertEqual(body(focus, stale), L("watch.noFocus"))
        settings.includeWatchlist = false
        XCTAssertEqual(body(focus, snapshot(watchOnly: true)), L("watch.noFocus"))
    }

    func testLiveChecksRequireTradingTimeFreshDataAndRespectScope() throws {
        var engine = MarketWatch()
        var plan = WatchSettings()
        func run(_ sample: PortfolioSnapshot, _ at: Date? = nil) -> [WatchEvent] {
            engine.observe(sample, settings: plan, reports: [], now: at ?? now, clock: clock)
        }
        XCTAssertTrue(run(snapshot()).isEmpty)
        plan.monitoring = true
        plan.includeWatchlist = false
        XCTAssertTrue(run(snapshot(watchOnly: true)).isEmpty)
        XCTAssertTrue(run(snapshot(at: now.addingTimeInterval(-31))).isEmpty)
        var cached = snapshot()
        cached.cachedSymbols.insert(mainland)
        XCTAssertTrue(run(cached).isEmpty)
        let lunch = QuoteClock.compact("20260605122000", market: .a)!
        XCTAssertTrue(run(snapshot(at: lunch), lunch).isEmpty)
        XCTAssertEqual(run(snapshot()).map(\.kind), [.rise])
        XCTAssertTrue(run(snapshot()).isEmpty)
        engine = try JSONDecoder().decode(MarketWatch.self, from: JSONEncoder().encode(engine))
        XCTAssertTrue(run(snapshot()).isEmpty)
        var alternate = snapshot()
        alternate.portfolioID = Portfolio.defaultID
        XCTAssertEqual(run(alternate).map(\.kind), [.rise])
        XCTAssertEqual(Set(run(snapshot(current: 96, high: 105)).map(\.kind)), [.fall, .pullback])
        XCTAssertTrue(run(snapshot(current: 96, high: 105)).isEmpty)
    }

    private func history(up: Bool, volume: Double?, grid: ResearchCalendar) -> ResearchBook {
        var book = ResearchBook(scope: nil, symbol: mainland)
        let dates = Array(grid.days.suffix(80))
        for (i, day) in dates.enumerated() {
            let end = i == dates.count - 1
            let close = up ? (end ? 135 : 40 + Double(i)) : (end ? 30 : 130 - Double(i))
            book.rows.append(
                PriceBar(
                    day: day, open: close, high: close + 0.5, low: close - 0.5,
                    close: close, volume: end ? volume : 100))
        }
        book.automatic = true
        book.rebuild(calendar: grid, sessions: [])
        return book
    }

    func testDailyWeeklySetupsUsePriorRangeAndEnterEvidenceWithoutPrices() throws {
        let f = ResearchFixture()
        let grid = f.grid
        let book = history(up: true, volume: 1200, grid: grid)
        for period in [ResearchCard.Cadence.daily, .weekly] {
            let card = try XCTUnwrap(book.cards.first { $0.cadence == period })
            let pick = try XCTUnwrap(card.rulePicks.first)
            guard case .setup(let setup) = card.signals[pick] else { return XCTFail("missing setup") }
            XCTAssertEqual(setup.side, .entry)
            XCTAssertEqual(setup.periods, period == .daily ? 20 : 10)
            let label = period == .daily ? L("lab.relative") : L("criteria.weeklyVolume")
            XCTAssertTrue(setup.detail.contains(label))
            let request = InsightRequest(research: ResearchEvidence(card, symbol: mainland), chinese: true)
            XCTAssertFalse(request.prompt.contains(mainland.code))
            XCTAssertFalse(request.prompt.contains(card.day))
            XCTAssertFalse(request.prompt.contains("135.00"))
            XCTAssertTrue(request.prompt.contains(label))
            if period == .weekly { XCTAssertFalse(request.prompt.contains(L("lab.relative"))) }
        }
        let report = WatchReport(book: book, calendar: grid)
        XCTAssertTrue(report.important && report.complete)
        XCTAssertNotNil(report.levels)
        XCTAssertGreaterThanOrEqual(report.lines.count, 2)
        let down = history(up: false, volume: nil, grid: grid)
        let downCard = try XCTUnwrap(down.latest)
        let first = try XCTUnwrap(downCard.rulePicks.first)
        guard case .setup(let exit) = downCard.signals[first] else { return XCTFail("missing breakdown") }
        XCTAssertEqual(exit.side, .exit)
        let quiet = history(up: true, volume: 100, grid: grid)
        XCTAssertFalse(
            quiet.latest!.signals.contains {
                if case .setup = $0 { return true }
                return false
            })
    }

    func testAutomaticInspectionRequiresBothOptInsAndRejectsUnverifiedText() async throws {
        let grid = ResearchCalendar(market: .a, now: now, clock: clock, depth: 160)
        var book = history(up: true, volume: 400, grid: grid)
        let event = WatchEvent(symbol: mainland, kind: .pullback, value: -0.052, at: now)
        var settings = WatchSettings()
        settings.monitoring = true
        func inspect(_ at: Date) -> WatchInspection? {
            WatchInspection(event: event, book: book, settings: settings, now: at, clock: clock)
        }
        XCTAssertNil(inspect(now))
        book.onDevice = true
        book.plan.model = LocalModel.qwen.rawValue
        XCTAssertNil(inspect(now))
        settings.reviewMoves = true
        XCTAssertNil(inspect(now.addingTimeInterval(61)))
        let review = try XCTUnwrap(inspect(now))
        XCTAssertEqual(review.model, .qwen)
        XCTAssertEqual(review.request.focus, .verify)
        XCTAssertTrue(review.request.prompt.contains("-5.20%"))
        XCTAssertFalse(review.request.prompt.contains(mainland.code))
        XCTAssertFalse(review.request.prompt.contains(book.latest!.day))
        let answer = try await review.review(using: WatchRanker(invalid: false))
        XCTAssertTrue(answer.contains(LocalModel.qwen.title))
        do {
            _ = try await review.review(using: WatchRanker(invalid: true))
            XCTFail("unexpected model text")
        } catch AnalysisFailure.invalidOutput {}
        book.automatic = false
        XCTAssertNil(inspect(now))
    }

    #if !SWIFT_PACKAGE
    func testActualCalendarTriggerResolvesTheScheduledMinuteWithoutSending() throws {
        let future = Date(timeIntervalSince1970: (floor(Date().timeIntervalSince1970 / 60) + 5) * 60)
        let reminder = WatchReminder(topic: .profit, date: future)
        let trigger = reminder.trigger
        XCTAssertFalse(trigger.repeats)
        let next = try XCTUnwrap(trigger.nextTriggerDate())
        XCTAssertEqual(next.timeIntervalSince(future), 0, accuracy: 0.01)
        XCTAssertNotEqual(reminder.id, WatchReminder(topic: .focus, date: future).id)
    }
    #endif

    func testHistoryGapAndAdjustedPriceMismatchSuppressBreakout() throws {
        let grid = ResearchCalendar(market: .a, now: now, clock: clock, depth: 160)
        var book = history(up: true, volume: 400, grid: grid)
        let report = WatchReport(book: book, calendar: grid)
        let levels = try XCTUnwrap(report.levels)
        XCTAssertEqual(levels.through, "2026-06-04")
        var plan = WatchSettings()
        plan.monitoring = true
        plan.move = 20
        var engine = MarketWatch()
        let mismatch = engine.observe(
            snapshot(current: 137, prior: 130), settings: plan, reports: [report], now: now, clock: clock)
        XCTAssertTrue(mismatch.isEmpty)
        let matches = engine.observe(
            snapshot(current: 137, prior: 135), settings: plan, reports: [report], now: now, clock: clock)
        XCTAssertEqual(matches.map(\.kind), [.breakout])
        book.rows.remove(at: book.rows.count - 5)
        XCTAssertNil(ChannelLevels(book: book, calendar: grid))
        let series = ResearchSeries(rows: book.rows, calendar: grid, through: grid.last!)
        XCTAssertNil(CandleSetup(series: series, weekly: false))
    }
}
