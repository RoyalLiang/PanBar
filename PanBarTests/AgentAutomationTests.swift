import XCTest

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
        let now = QuoteClock.compact("20260618100000", market: .a)!
        XCTAssertTrue(ledger.reserve(work, at: now))
        ledger.record(try work.report(nil, at: now), error: RemoteFailure.limited, now: now)
        XCTAssertFalse(ledger.reserve(week, at: now.addingTimeInterval(1799)))
        XCTAssertFalse(ledger.reserve(work, at: now.addingTimeInterval(3599)))
        XCTAssertTrue(ledger.reserve(work, at: now.addingTimeInterval(3600)))
        XCTAssertEqual(ledger.used(at: now), 2)
        XCTAssertFalse(ledger.reserve(week, at: now.addingTimeInterval(3700)))
        XCTAssertTrue(ledger.budgetReached)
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
