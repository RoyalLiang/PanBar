import XCTest

#if canImport(GRDB)
import GRDB
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private final class AgentService: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "example.invalid", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch url.path {
        case "/v1/chat/completions":
            body = #"{"choices":[{"message":{"role":"assistant","content":"F1|CHECK"},"finish_reason":"stop"}]}"#
        case "/v1/messages":
            body = #"{"content":[{"type":"text","text":"F1|CHECK"}],"stop_reason":"end_turn"}"#
        default:
            body =
                #"{"status":"completed","output":[{"type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"F1|CHECK"}]}]}"#
        }
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor AgentProbe {
    var calls = 0
    func count() -> Int {
        calls += 1
        return calls
    }
}

final class AgentAutomationTests: XCTestCase {
    private let f = ResearchFixture()
    private let clock = MarketClock()
    private func profile(_ api: RemoteAPI = .chat) throws -> RemoteProfile {
        try RemoteProfile(api: api, address: "https://example.invalid", model: "model-42", key: "fixture-secret")
    }
    private func book() throws -> ResearchBook {
        var b = try f.sample()
        b.automatic = true
        b.stamp = UUID()
        return b
    }
    private func grant(_ options: AgentOptions = AgentOptions(live: true), profile p: RemoteProfile? = nil) throws
        -> AgentGrant
    {
        try AgentGrant(scope: Portfolio.defaultID, symbols: [f.symbol], options: options, profile: p ?? profile())
    }

    func testOnlyAuthorizedActivePlansAndCurrentCompletedPeriods() throws {
        var b = try book()
        let g = try grant()
        func work(_ cycle: AgentCycle, _ now: Date) -> AgentWork? {
            AgentWork(grant: g, book: b, cycle: cycle, now: now, clock: clock)
        }
        let daily = try XCTUnwrap(work(.daily, f.now))
        let weekly = try XCTUnwrap(work(.weekly, f.now))
        XCTAssertEqual(daily.range?.high, f.bars.dropLast().suffix(20).map(\.high).max())
        XCTAssertEqual(weekly.range?.count, 10)
        XCTAssertNotEqual(daily.key, weekly.key)
        XCTAssertNotNil(daily.range?.distances)
        XCTAssertNotNil(try daily.report(nil, at: f.now).counterpoint)
        XCTAssertNil(work(.daily, f.now.addingTimeInterval(-1)))
        XCTAssertNil(work(.weekly, f.now.addingTimeInterval(-1)))
        XCTAssertNil(work(.daily, f.now.addingTimeInterval(5 * 86400)))
        XCTAssertNil(work(.live, f.now))
        b.plan.frequency = .weekly
        XCTAssertNil(work(.daily, f.now))
        b.automatic = false
        XCTAssertNil(work(.weekly, f.now))
        b.automatic = true
        let other = AgentGrant(scope: nil, symbols: [f.symbol], options: g.options, profile: try profile())
        XCTAssertNil(AgentWork(grant: other, book: b, cycle: .weekly, now: f.now, clock: clock))
        XCTAssertFalse(AgentOptions(daily: false, weekly: false).valid)
        XCTAssertFalse(AgentOptions(limit: 101).valid)
    }

    func testMainlandAgentAcrossNewYearAndSpringFestival() throws {
        let g = try grant()
        // On a Monday the last completed week can still be eligible. Never use the new partial week.
        for (day, weeklyClose) in [
            ("2026-12-31", "2026-12-31"), ("2027-01-04", "2026-12-31"),
            ("2027-02-04", "2027-02-04"), ("2027-02-15", "2027-02-04"),
            ("2027-12-31", "2027-12-31"), ("2028-01-03", "2027-12-31"),
        ] {
            let asOf = try XCTUnwrap(ISO8601DateFormatter().date(from: day + "T07:15:00Z"))
            let grid = ResearchCalendar(market: .a, now: asOf, clock: clock)
            let bars = grid.days.suffix(80).map {
                PriceBar(day: $0, open: 100, high: 102, low: 99, close: 101, volume: 100)
            }
            var b = ResearchBook(scope: Portfolio.defaultID, symbol: f.symbol)
            b.automatic = true
            b.apply(.bars(bars))
            b.rebuild(calendar: grid, sessions: [])
            func close(_ cycle: AgentCycle, at date: Date) -> String? {
                AgentWork(grant: g, book: b, cycle: cycle, now: date, clock: clock)?.card?.day
            }
            XCTAssertEqual(grid.last, day)
            XCTAssertNil(close(.daily, at: asOf.addingTimeInterval(-1)), day)
            XCTAssertEqual(close(.daily, at: asOf), day.hasPrefix("2028") ? nil : day, day)
            XCTAssertEqual(close(.weekly, at: asOf), weeklyClose, day)
        }
    }

    func testRetestUsesOriginalBoundaryAndFirstFailureWithNoLookAhead() throws {
        let g = try grant()
        let days = f.grid.days.suffix(40)
        for breakout in [true, false] {
            var b = try book()
            let rows = days.enumerated().map { index, day -> PriceBar in
                let closes: [Double] = breakout ? [110, 109, 101, 105] : [90, 91, 99, 95]
                let value = index < 36 ? 100 : closes[index - 36]
                return PriceBar(
                    day: day, open: value, high: value + 1, low: value - 1, close: value,
                    volume: index == 36 ? 200 : 100)
            }
            b.apply(.bars(rows))
            b.rebuild(calendar: f.grid, sessions: [])
            let work = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: .daily, now: f.now, clock: clock))
            let report = try work.report(nil, at: f.now)
            let retest = try XCTUnwrap(report.retest)
            XCTAssertEqual(retest.day, rows[36].day)
            XCTAssertEqual(retest.side, breakout ? .entry : .exit)
            XCTAssertEqual(retest.level, breakout ? 101 : 99)
            XCTAssertEqual(retest.invalidated, rows[38].day)
            XCTAssertEqual(retest.periods, 3)
            XCTAssertFalse(work.request.prompt.contains(retest.day))
            let earlier = try XCTUnwrap(b.cards.first { $0.day == rows[37].day && $0.cadence == .daily })
            let before = try XCTUnwrap(AgentRetest(book: b, calendar: f.grid, through: earlier))
            XCTAssertNil(before.invalidated)
            b.rows.remove(at: 37)
            b.rebuild(calendar: f.grid, sessions: [])
            XCTAssertNil(AgentRetest(book: b, calendar: f.grid, through: try XCTUnwrap(b.latest)))
        }
    }

    func testLiveUsesOnlyFreshEventsAndRequiresTheFirstCitation() throws {
        let b = try book()
        let g = try grant()
        let at = QuoteClock.compact("20260622100500", market: .a)!
        let event = WatchEvent(
            symbol: f.symbol, kind: .fall, value: -0.05, at: at, sessionChange: -0.05, fromHigh: -0.09)
        func work(_ t: Date) -> AgentWork? {
            AgentWork(grant: g, book: b, cycle: .live, event: event, now: t, clock: clock)
        }
        let live = try XCTUnwrap(work(at))
        XCTAssertNotNil(live.card)
        XCTAssertEqual(live.range?.count, 20)
        XCTAssertNil(work(at.addingTimeInterval(61)))
        XCTAssertNil(work(at.addingTimeInterval(-6)))
        XCTAssertThrowsError(try live.request.interpret("F1|WHY"))
        XCTAssertThrowsError(try live.report(live.request.interpret("F2|CHECK"), at: at))
        let report = try live.report(live.request.interpret("F1|CHECK\nF2|CHECK"), at: at)
        XCTAssertTrue(report.breached)
        XCTAssertNil(report.setup)
        XCTAssertEqual(report.id, event.id)
        XCTAssertTrue(report.remote)
        XCTAssertEqual(report.sections.first?.signal, .intraday(.fall, -0.05))
    }

    func testMissingHistoryCannotCreateCloseOrPriceLevels() throws {
        let at = QuoteClock.compact("20260622100500", market: .a)!
        var b = try book()
        b.cards = []
        let g = try grant()
        var e = WatchEvent(symbol: b.symbol, kind: .rise, value: 0.03, at: at)
        func live() -> AgentWork? {
            AgentWork(grant: g, book: b, cycle: .live, event: e, now: at, clock: clock)
        }
        XCTAssertNil(live())
        e.sessionChange = 0.03
        e.fromHigh = -0.02
        let result = try XCTUnwrap(live())
        XCTAssertEqual(result.signals, [.intraday(.rise, 0.03), .liveRange(0.03, -0.02)])
        XCTAssertNil(result.range)
        XCTAssertNil(result.card)
        XCTAssertNil(AgentWork(grant: g, book: b, cycle: .daily, now: at, clock: clock))
    }

    func testPersonalizedRequestOverThreeProtocolsAndRejectsUntrustedText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgentService.self]
        let client = RemoteAnalysisClient(configuration: config)
        let b = try book()
        for api in RemoteAPI.allCases {
            let p = try profile(api)
            let g = try grant(AgentOptions(style: .defense, tolerance: 7), profile: p)
            let work = try XCTUnwrap(
                AgentWork(grant: g, book: b, cycle: .daily, now: f.now, clock: clock, chinese: false))
            let request = try client.makeRequest(profile: p, input: work.request)
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            for secret in [
                f.symbol.code, "fixture-secret", "2026-06-18", "private-source", "67.34",
                Portfolio.defaultID.uuidString,
            ] {
                XCTAssertFalse(body.contains(secret))
            }
            XCTAssertFalse(work.signals.contains { $0.topic == .exposure })
            XCTAssertTrue(body.contains("7%"))
            XCTAssertTrue(body.contains("downside risk"))
            let answer = try await client.explain(work.request, using: p)
            let report = try work.report(answer, at: f.now)
            XCTAssertEqual(report.sections.first?.signal, work.signals.first)
            XCTAssertTrue(report.remote)
            XCTAssertThrowsError(try work.report([answer[0], answer[0]], at: f.now))
            XCTAssertThrowsError(
                try work.report([InsightFinding(fact: answer[0].fact, explanation: "Buy now")], at: f.now))
            XCTAssertThrowsError(try work.request.interpret("F55|WHY\nF2|Buy now"))
            let fallback = try work.report(nil, at: f.now)
            XCTAssertFalse(fallback.remote)
            if case .windowRisk = fallback.sections.first?.signal {} else { XCTFail("Missing drawdown") }
        }
    }

    func testLegacyCredentialsAndEditingEvenJustKeyInvalidatesGrant() throws {
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(profile())) as? [String: Any])
        json["revision"] = nil
        let legacy = try JSONDecoder().decode(RemoteProfile.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(legacy.authorizationID, legacy.id)
        let g = try grant(profile: legacy)
        let changed = try RemoteProfile(
            api: legacy.api, address: legacy.endpoint.absoluteString, model: legacy.model, key: "other",
            editing: legacy)
        XCTAssertEqual(changed.id, legacy.id)
        XCTAssertFalse(g.matches(changed))
    }

    func testBudgetRetryAndLimitArePerAttemptAndPerDay() throws {
        let g = try grant(AgentOptions(limit: 2))
        let b = try book()
        let work = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: .daily, now: f.now, clock: clock))
        let week = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: .weekly, now: f.now, clock: clock))
        var ledger = AgentLedger(grant: g)
        let now = Calendar.current.startOfDay(for: f.now).addingTimeInterval(12 * 3600)
        XCTAssertTrue(ledger.reserve(work, at: now))
        ledger.record(try work.report(nil, at: now), error: RemoteFailure.limited, now: now)
        XCTAssertFalse(ledger.reserve(week, at: now.addingTimeInterval(1799)))
        XCTAssertFalse(ledger.reserve(work, at: now.addingTimeInterval(3599)))
        XCTAssertTrue(ledger.reserve(work, at: now.addingTimeInterval(3600)))
        XCTAssertEqual(ledger.used(at: now), 2)
        XCTAssertFalse(ledger.reserve(week, at: now.addingTimeInterval(3700)))
        XCTAssertEqual(ledger.used(at: now), g.options.limit)
        XCTAssertTrue(ledger.reserve(week, at: now.addingTimeInterval(86400)))
    }

    @MainActor private func drain(_ agent: RemoteAgent) async throws {
        for _ in 0..<500 where agent.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(agent.isBusy)
    }

    @MainActor func testSchedulerRequiresOptInPersistsSuccessAndKeepsCostsOnRevocation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let b = try book()
        let date = f.now
        let g = try grant(profile: p)
        let probe = AgentProbe()
        func engine() -> RemoteAgent {
            RemoteAgent(defaults: defaults, clock: clock, books: { _ in b }, profiles: { [p] }, now: { date }) {
                request, _ in
                _ = await probe.count()
                return try request.interpret("F1|CHECK")
            }
        }
        let a = engine()
        func schedule(_ agent: RemoteAgent) {
            agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        }
        schedule(a)
        XCTAssertFalse(a.isBusy)
        try a.approve(g)
        a.schedule(scope: b.scope, keys: [b.id], active: [apple])
        XCTAssertFalse(a.isBusy)
        schedule(a)
        schedule(a)
        try await drain(a)
        XCTAssertEqual(Set(a.ledger(b.scope).reports.map(\.cycle)), [.daily, .weekly])
        let restored = engine()
        schedule(restored)
        try await drain(restored)
        let calls = await probe.calls
        XCTAssertEqual(calls, 2)
        let stored = String(decoding: try XCTUnwrap(defaults.data(forKey: "agent.background.v1")), as: UTF8.self)
        for secret in ["fixture-secret", "model-42", "example.invalid"] { XCTAssertFalse(stored.contains(secret)) }
        restored.validateProfiles([])
        XCTAssertNil(restored.ledger(b.scope).grant)
        XCTAssertTrue(restored.ledger(b.scope).reports.isEmpty)
        XCTAssertEqual(restored.ledger(b.scope).used(at: date), 2)
        restored.reset()
        XCTAssertNil(engine().ledger(b.scope).grant)
    }

    @MainActor func testLiveFromFreshSnapshotUsesOnlyGrantedSymbolsAndNoDuplicateTrigger() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let b = try book()
        let at = QuoteClock.compact("20260622100500", market: .a)!
        let holding = Holding(symbol: mainland, name: "Fixture", quantity: 100, costPrice: 90)
        let input = PortfolioInputs(holdings: [holding], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        let quote = Quote(
            symbol: mainland, name: "Fixture", price: 104, prevClose: 100, open: 101, high: 105, low: 100,
            volume: 500, currency: .cny, timestamp: at, isClosed: false)
        var snap = PortfolioService.assemble(
            input, updates: [mainland: quote], cached: [:], converter: CurrencyConverter(fromCache: [:]), now: at,
            openMarkets: [.a])
        snap.portfolioID = b.scope
        var monitor = MarketWatch()
        var plan = WatchSettings()
        plan.monitoring = true
        let events = monitor.observe(snap, settings: plan, reports: [], now: at, clock: clock)
        XCTAssertEqual(events.map(\.kind), [.rise])
        let agent = RemoteAgent(defaults: defaults, clock: clock, books: { _ in b }, profiles: { [p] }, now: { at }) {
            request, _ in
            try request.interpret("F1|CHECK")
        }
        try agent.approve(grant(AgentOptions(live: true, daily: false, weekly: false, tolerance: 1), profile: p))
        agent.schedule(scope: b.scope, keys: [], active: [mainland], events: events + events)
        try await drain(agent)
        agent.schedule(scope: b.scope, keys: [], active: [mainland], events: events)
        try await drain(agent)
        let state = agent.ledger(b.scope)
        XCTAssertEqual(state.used(at: at), 1)
        let report = try XCTUnwrap(state.reports.first)
        XCTAssertTrue(report.remote)
        XCTAssertFalse(report.breached, "The previous close's historical drawdown must not trigger a live breach.")
        XCTAssertEqual(try XCTUnwrap(report.drawdown), -1.0 / 105.0, accuracy: 1e-8)
        XCTAssertNotNil(report.impact(snap))
        snap.staleFX = true
        XCTAssertNil(report.impact(snap))
    }

    @MainActor func testDryRunMatchesDispatchWithoutReadingCredentialsOrConsumingQuota() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let b = try book()
        let g = try grant()
        let date = f.now
        let agent = RemoteAgent(
            defaults: defaults, clock: clock, books: { _ in b },
            profiles: {
                XCTFail("Preview requested a key")
                return []
            }, now: { date }
        ) { _, _ in
            XCTFail("Preview sent a request")
            return []
        }
        let preview = await agent.inspect(g, symbol: b.symbol, events: [], monitored: false, offline: false).items
        XCTAssertEqual(preview.map(\.context.cycle), [.daily, .weekly])
        let expected = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: .daily, now: date, clock: clock))
        XCTAssertEqual(expected.request.prompt, preview.first?.request.prompt)
        XCTAssertEqual(expected.request.instructions, preview.first?.request.instructions)
        let unknown = await agent.inspect(g, symbol: apple, events: [], monitored: false, offline: false).items
        XCTAssertTrue(unknown.isEmpty)
        XCTAssertEqual(agent.ledger(b.scope), AgentLedger())
        XCTAssertNil(defaults.data(forKey: "agent.background.v1"))
    }

    #if canImport(GRDB)
    @MainActor func testSQLiteCloseRunnerAndAgentReplaceCorrectedReportAndHonorPause() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        let pool = try DatabasePool(path: path.appendingPathComponent("agent.sqlite").path)
        defer { try? pool.close() }
        try Migrations.register(pool)
        let repository = PortfolioRepository(dbPool: pool)
        let runner = ResearchRunner(repository: repository, clock: clock)
        var plan = try f.sample()
        plan.automatic = true
        plan.plan.frequency = .daily
        _ = try await repository.saveResearch(plan)
        let date = f.now
        let p = try profile()
        let agent = RemoteAgent(
            defaults: defaults, clock: clock, books: { try await repository.research($0) }, profiles: { [p] },
            now: { date }
        ) { request, _ in
            try request.interpret("F1|CHECK")
        }
        try agent.approve(grant(profile: p))
        for pass in 1...2 {
            _ = try await runner.run(plan.id, now: date, online: false)
            let keys = try await repository.researchKeys(automaticOnly: true)
            agent.schedule(scope: plan.scope, keys: keys, active: [plan.symbol])
            try await drain(agent)
            let state = agent.ledger(plan.scope)
            XCTAssertEqual(state.used(at: date), pass)
            XCTAssertEqual(state.reports.count, 1)
            XCTAssertEqual(state.reports.first?.revision, pass)
            let current = try await repository.research(plan.id)
            plan = try XCTUnwrap(current)
            if pass == 1 {
                let old = try XCTUnwrap(plan.rows.popLast())
                plan.rows.append(
                    PriceBar(
                        day: old.day, open: old.open, high: old.high, low: old.low, close: old.close + 0.1,
                        volume: old.volume))
            } else {
                plan.automatic = false
            }
            _ = try await repository.saveResearch(plan)
        }
        let visible = try await repository.watchReports(scope: plan.scope, now: date, clock: clock)
        XCTAssertTrue(visible.isEmpty)
        let preview = await agent.inspect(
            try grant(profile: p), symbol: plan.symbol, events: [], monitored: true, offline: false)
        XCTAssertTrue(preview.items.isEmpty)
        XCTAssertEqual(preview.checks.first?.state, .noPlan)
    }
    #endif

    @MainActor func testAuthFailurePausesAndReturnsLocalFallback() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let b = try book()
        let date = f.now
        let a = RemoteAgent(defaults: defaults, clock: clock, books: { _ in b }, profiles: { [p] }, now: { date }) {
            _, _ in throw RemoteFailure.authentication
        }
        try a.approve(grant(profile: p))
        a.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        try await drain(a)
        let state = a.ledger(b.scope)
        XCTAssertTrue(state.disabled)
        XCTAssertEqual(state.reports.map(\.remote), [false])
        XCTAssertEqual(state.used(at: date), 1)
    }

    @MainActor func testBookChangeAndCancellationDropLateResponse() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let b = try book()
        let date = f.now
        let probe = AgentProbe()
        let agent = RemoteAgent(
            defaults: defaults, clock: clock,
            books: { _ in
                var result = b
                if await probe.count() > 1 { result.stamp = UUID() }
                return result
            }, profiles: { [p] }, now: { date }
        ) { request, _ in try request.interpret("F1|CHECK") }
        try agent.approve(grant(profile: p))
        agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        try await drain(agent)
        XCTAssertEqual(agent.ledger(b.scope).used(at: date), 1)
        XCTAssertTrue(agent.ledger(b.scope).reports.isEmpty)
        agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        agent.cancel()
        XCTAssertFalse(agent.isBusy)
        XCTAssertEqual(agent.ledger(b.scope).used(at: date), 1)
    }
}

extension AgentAutomationTests {
    @MainActor func testBasketRequiresSeparateOptInAndEveryAuthorizedClose() async throws {
        let plans = try DeskFixture().pair()
        let symbols = Set(plans.map(\.symbol))
        let p = try profile()
        let legacy = try JSONDecoder().decode(
            AgentOptions.self,
            from: Data(#"{"live":true,"daily":true,"weekly":true,"style":"trend","tolerance":8,"limit":4}"#.utf8))
        let old = AgentGrant(scope: Portfolio.defaultID, symbols: symbols, options: legacy, profile: p)
        let g = AgentGrant(
            scope: Portfolio.defaultID, symbols: symbols,
            options: AgentOptions(daily: false, weekly: false, portfolio: true), profile: p)
        func make(_ books: [ResearchBook], _ grant: AgentGrant) async -> BasketWork? {
            await BasketWork.prepare(books, grant: grant, now: f.now, clock: clock)
        }
        let skipped = await make(plans, old)
        XCTAssertNil(skipped)
        let denied = await make(plans, AgentGrant(scope: nil, symbols: symbols, options: g.options, profile: p))
        XCTAssertNil(denied)
        var partial = plans
        partial[0].automatic = false
        let paused = await make(partial, g)
        XCTAssertNil(paused)
        partial[0].automatic = true
        partial[0].plan.frequency = .weekly
        let weekly = await make(partial, g)
        XCTAssertNil(weekly)
        let duplicate = await make([plans[0], plans[0]], g)
        XCTAssertNil(duplicate)
        let approved = await make(plans, g)
        let work = try XCTUnwrap(approved)
        for value in ["600519", "300750", "2026-06-18", "fixture-secret", "9375", Portfolio.defaultID.uuidString] {
            XCTAssertFalse(work.request.prompt.contains(value))
        }
        XCTAssertThrowsError(try work.request.interpret("F94|WHY"))
        let answer = try work.request.interpret("F1|CHECK")
        XCTAssertThrowsError(try work.report(answer + answer, at: f.now))
        XCTAssertFalse(try work.report(nil, at: f.now).remote)
    }

    @MainActor func testBasketPreviewAndRestartDoNotConsumeExtraQuota() async throws {
        let plans = try DeskFixture().pair()
        let symbols = Set(plans.map(\.symbol))
        let p = try profile()
        let g = AgentGrant(
            scope: Portfolio.defaultID, symbols: symbols, options: AgentOptions(limit: 1, portfolio: true), profile: p
        )
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let date = f.now
        let probe = AgentProbe()
        func engine() -> RemoteAgent {
            RemoteAgent(
                defaults: defaults, clock: clock, books: { id in plans.first { $0.id == id } }, profiles: { [p] },
                now: { date }
            ) { request, _ in
                _ = await probe.count()
                return try request.interpret("F1|CHECK")
            }
        }
        let agent = engine()
        let preview = await agent.basketPreview(g, members: Array(symbols))
        XCTAssertNotNil(preview)
        XCTAssertEqual(agent.ledger(g.scope).used(at: date), 0)
        try agent.approve(g)
        agent.schedule(scope: g.scope, keys: [plans[0].id], active: symbols.subtracting([plans[0].symbol]))
        XCTAssertFalse(agent.isBusy)
        for _ in 0..<2 { agent.schedule(scope: g.scope, keys: plans.map(\.id), active: symbols) }
        try await drain(agent)
        let restored = engine()
        restored.schedule(scope: g.scope, keys: plans.map(\.id), active: symbols)
        try await drain(restored)
        let ledger = restored.ledger(g.scope)
        XCTAssertEqual(ledger.baskets?.first?.remote, true)
        XCTAssertEqual(ledger.baskets?.count, 1)
        XCTAssertEqual(ledger.used(at: date), 1)
        XCTAssertTrue(ledger.reports.isEmpty)
        let calls = await probe.calls
        XCTAssertEqual(calls, 1)
        restored.validateProfiles([])
        XCTAssertTrue((restored.ledger(g.scope).baskets ?? []).isEmpty)
    }
}

private actor AgentBarrier {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}

extension AgentAutomationTests {
    func testBackgroundRejectsMixedOutputAndExtraSelectionsWithoutChangingManualReview() throws {
        let job = try XCTUnwrap(AgentWork(grant: grant(), book: book(), cycle: .daily, now: f.now, clock: clock))
        for answer in [
            "F1|WHY\nF1|CHECK", "F1|WHY\nF99|WHY", "F1|WHY\nunsupported guidance",
            "F1|WHY\nF2|CHECK\nF3|WHY\nF4|CHECK", "F1|WHY |",
        ] {
            XCTAssertThrowsError(try job.request.interpret(answer))
        }
        XCTAssertEqual(try job.request.interpret(" F1 | CHECK \r\nF2|WHY\n").count, 2)
        let input = InsightRequest(
            research: ResearchEvidence(symbol: f.symbol, day: "", signals: job.signals), chinese: false)
        XCTAssertEqual(try input.interpret("F1|WHY\nF1|CHECK").count, 1)
    }

    func testCriteriaUseClosedPeriodsAndExplainMissingVolume() throws {
        let b = try book()
        let g = try grant()
        for cycle in [AgentCycle.daily, .weekly] {
            let work = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: cycle, now: f.now, clock: clock))
            let result = try work.report(nil, at: f.now)
            let check = try XCTUnwrap(result.range?.criteria)
            XCTAssertEqual(check.periods, cycle == .daily ? 20 : 10)
            XCTAssertEqual(check.side, result.setup?.side)
            XCTAssertEqual(check.entryGaps.isEmpty, check.side == .entry)
            XCTAssertEqual(check.exitGaps.isEmpty, check.side == .exit)
            var json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
            var range = try XCTUnwrap(json["range"] as? [String: Any])
            range.removeValue(forKey: "criteria")
            json["range"] = range
            let restored = try JSONDecoder().decode(
                AgentReport.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertNil(restored.range?.criteria)
            XCTAssertEqual(restored.id, result.id)
        }
        let rows = Array(DeskFixture().plan().rows.suffix(21))
        let exit = try XCTUnwrap(CandleCriteria(rows: rows, weekly: false, comparableVolume: false))
        XCTAssertEqual(exit.side, .exit)
        XCTAssertNil(exit.volumeRatio)
        XCTAssertTrue(exit.entryGaps.contains(L("criteria.noVolume")))
        XCTAssertTrue(exit.exitGaps.isEmpty)
        XCTAssertNil(CandleCriteria(rows: Array(rows.dropFirst()), weekly: false, comparableVolume: true))
        let at = try XCTUnwrap(QuoteClock.compact("20260622100500", market: .a))
        let event = WatchEvent(symbol: f.symbol, kind: .fall, value: -0.04, at: at)
        let live = try XCTUnwrap(AgentWork(grant: g, book: b, cycle: .live, event: event, now: at, clock: clock))
        XCTAssertNotNil(live.range)
        XCTAssertNil(live.range?.criteria)
    }

    @MainActor func testLiveInterruptsPendingWeeklyReviewAndDuplicateChecksDoNotDoubleCharge() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let b = try book()
        let at = try XCTUnwrap(QuoteClock.compact("20260622100500", market: .a))
        let g = try grant(AgentOptions(live: true, limit: 2), profile: p)
        let barrier = AgentBarrier()
        let probe = AgentProbe()
        let agent = RemoteAgent(defaults: defaults, clock: clock, books: { _ in b }, profiles: { [p] }, now: { at }) {
            input, _ in
            if await probe.count() == 1 { await barrier.wait() }
            return try input.interpret("F1|CHECK")
        }
        try agent.approve(g)
        agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        for _ in 0..<300 {
            if await barrier.waiting { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let started = await barrier.waiting
        XCTAssertTrue(started)
        XCTAssertNotNil(agent.activity)
        XCTAssertEqual(agent.queueDepth, 1)
        let event = WatchEvent(symbol: b.symbol, kind: .fall, value: -0.04, at: at)
        let expired = WatchEvent(symbol: b.symbol, kind: .fall, value: -0.05, at: at.addingTimeInterval(-61))
        for _ in 0..<2 {
            agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
            agent.schedule(scope: b.scope, keys: [], active: [b.symbol], events: [expired, event, event])
        }
        XCTAssertEqual(agent.queueDepth, 2)
        let check = await agent.inspect(g, symbol: b.symbol, events: [event], monitored: true, offline: false)
        XCTAssertEqual(check.checks.map(\.state), [.queued, .processing, .queued])
        await barrier.release()
        try await drain(agent)
        let ledger = agent.ledger(b.scope)
        XCTAssertEqual(ledger.used(at: at), 2)
        XCTAssertEqual(ledger.reports.map(\.cycle), [.live, .daily])
        XCTAssertNil(agent.activity)
        XCTAssertEqual(agent.queueDepth, 0)
        let final = await agent.inspect(g, symbol: b.symbol, events: [event], monitored: true, offline: false)
        XCTAssertEqual(final.checks.map(\.state), [.completed, .completed, .budget])
    }

    @MainActor func testInspectionExplainsPlanGapsAndAccurateRetryTimeWithoutCost() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = try profile()
        let g = try grant(profile: p)
        let at = f.now
        var plan = try book()
        plan.plan.frequency = .daily
        let b = plan
        let agent = RemoteAgent(defaults: defaults, clock: clock, books: { _ in b }, profiles: { [p] }, now: { at }) {
            _, _ in throw RemoteFailure.limited
        }
        let draft = await agent.inspect(g, symbol: b.symbol, events: [], monitored: false, offline: false)
        XCTAssertEqual(draft.checks.map(\.state), [.noMonitoring, .needsApproval, .frequency])
        try agent.approve(g)
        let offline = await agent.inspect(g, symbol: b.symbol, events: [], monitored: true, offline: true)
        XCTAssertEqual(offline.checks.map(\.state), [.noEvent, .offline, .frequency])
        XCTAssertEqual(agent.ledger(b.scope).used(at: at), 0)
        agent.schedule(scope: b.scope, keys: [b.id], active: [b.symbol])
        try await drain(agent)
        let limited = await agent.inspect(g, symbol: b.symbol, events: [], monitored: false, offline: false)
        XCTAssertEqual(limited.checks[1].state, .cooldown(at.addingTimeInterval(3600)))
        XCTAssertEqual(agent.ledger(b.scope).used(at: at), 1)
        XCTAssertFalse(try XCTUnwrap(agent.ledger(b.scope).reports.first).remote)
    }

    @MainActor func testChangedBookCannotDiscardProviderPauseOrStartNextTask() async throws {
        let plans = try DeskFixture().pair()
        let symbols = Set(plans.map(\.symbol))
        let at = f.now
        let p = try profile()
        let g = AgentGrant(scope: Portfolio.defaultID, symbols: symbols, options: AgentOptions(), profile: p)
        for error in [RemoteFailure.authentication, .limited] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let reads = AgentProbe()
            let agent = RemoteAgent(
                defaults: defaults, clock: clock,
                books: { id in
                    var plan = plans.first { $0.id == id }
                    if await reads.count() > 1 { plan?.stamp = UUID() }
                    return plan
                }, profiles: { [p] }, now: { at }
            ) { _, _ in throw error }
            try agent.approve(g)
            agent.schedule(scope: g.scope, keys: plans.map(\.id), active: symbols)
            try await drain(agent)
            let state = agent.ledger(g.scope)
            XCTAssertTrue(state.reports.isEmpty)
            XCTAssertEqual(state.used(at: at), 1)
            XCTAssertEqual(state.disabled, error == .authentication)
            XCTAssertEqual(state.retryAfter, error == .limited ? at.addingTimeInterval(1800) : nil)
        }
    }

    @MainActor func testSmallBudgetRotatesAwayFromMostRecentlyReviewedSymbol() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let plans = try DeskFixture().pair().sorted { $0.symbol.storageKey < $1.symbol.storageKey }
        let p = try profile()
        let at = f.now
        let symbols = Set(plans.map(\.symbol))
        let g = AgentGrant(
            scope: Portfolio.defaultID, symbols: symbols, options: AgentOptions(weekly: false, limit: 1), profile: p)
        let old = try XCTUnwrap(AgentWork(grant: g, book: plans[0], cycle: .daily, now: at, clock: clock))
        let state = AgentLedger(grant: g, reports: [try old.report(nil, at: at.addingTimeInterval(-86400))])
        defaults.set(try JSONEncoder().encode([Portfolio.defaultID.uuidString: state]), forKey: "agent.background.v1")
        let agent = RemoteAgent(
            defaults: defaults, clock: clock, books: { id in plans.first { $0.id == id } }, profiles: { [p] },
            now: { at }
        ) { input, _ in try input.interpret("F1|CHECK") }
        agent.schedule(scope: g.scope, keys: plans.map(\.id), active: symbols)
        try await drain(agent)
        XCTAssertEqual(agent.ledger(g.scope).reports.first?.symbol, plans[1].symbol)
        XCTAssertEqual(agent.ledger(g.scope).used(at: at), 1)
    }
}

extension AgentAutomationTests {
    func testRepricedHistoryCannotReuseAnOldReviewWithTheSameRelativeSignal() throws {
        var plan = DeskFixture().plan()
        let g = AgentGrant(scope: plan.scope, symbols: [plan.symbol], options: AgentOptions(), profile: try profile())
        let job = try XCTUnwrap(AgentWork(grant: g, book: plan, cycle: .daily, now: f.now, clock: clock))
        let report = try job.report(job.request.interpret("F1|CHECK"), at: f.now)
        func signal() throws -> SignalObservation {
            try XCTUnwrap(
                SignalObservation.history(plan, calendar: f.grid).first { !$0.weekly && $0.day == report.day })
        }
        XCTAssertTrue(try signal().reviewed(by: report))
        plan.yahoo = true
        XCTAssertFalse(try signal().reviewed(by: report))
        plan.yahoo = false
        plan.rows = plan.rows.map {
            PriceBar(
                day: $0.day, open: $0.open * 2, high: $0.high * 2, low: $0.low * 2, close: $0.close * 2,
                volume: $0.volume)
        }
        XCTAssertEqual(try signal().setup, report.setup)
        XCTAssertFalse(try signal().reviewed(by: report))
    }
}
